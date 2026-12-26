// GPL-3.0 · BatchDownloadDialog, DownloadListScreen and DownloadPreferenceControls
import SwiftUI

struct CachePicker: View {
    let preferredKey:String?
    let request:FeedCacheRequest?
    @State private var items:[Media]
    @State private var choices = Pai.quality.keys.sorted(by:>)
    @State private var replies:[String:FeedCacheRequest.Probe] = [:]
    @State private var problems:[String] = []
    @State private var loading = false
    @State private var retry = 0
    @State private var attempted = 0
    @State private var prepared = false
    init(item:Media,parts:[Part]) {
        preferredKey = item.key
        request = nil
        _items = State(initialValue:CacheJob.candidates(item,parts:parts))
    }
    init(request:FeedCacheRequest) {
        preferredKey = nil
        self.request = request
        _items = State(initialValue:[])
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var selection = Set<String>()
    @State private var quality = 80
    @State private var audio = TrackPreference.saved().audio
    @State private var resources = CacheOptions()
    @State private var pickerScope:HistoryScope?
    private var available:Set<String> {
        Set(items.map(\.key)).subtracting(library.downloading).subtracting(library.stored.map(\.id))
    }
    var body:some View {
        let selectable = available
        let count = selection.intersection(selectable).count
        NavigationStack {
            List {
                if let request {
                    Section {
                        if loading {
                            ProgressView(value:Double(attempted),total:Double(max(1,request.videos.count))) {
                                Text("读取分集和画质 \(attempted)/\(request.videos.count)")
                            }
                        } else {
                            Text("已取得 \(items.count) 个分集，可新加 \(selectable.count) 项")
                            if !problems.isEmpty {
                                DisclosureGroup("未完成 \(problems.count) 项") {
                                    ForEach(problems.indices,id:\.self) { i in Text(problems[i]).font(.footnote) }
                                }
                                Button("重试未完成的视频") { retry += 1 }
                            }
                        }
                    } footer: {
                        Text("按列表顺序显示普通视频。画质取自每个视频的首个分集，其他分集可能有所不同。点“加入”后才开始缓存。")
                    }
                }
                if !items.isEmpty {
                    Section {
                        Picker("优先画质",selection:$quality) {
                            ForEach(choices,id:\.self) { id in Text(Pai.quality[id] ?? "").tag(id) }
                        }
                        SoundPreference(audio:$audio,followsLast:false)
                        Toggle("同时保存字幕",isOn:$resources.captions)
                        Toggle("同时保存弹幕",isOn:$resources.danmaku)
                    } footer: {
                        Text("每集保存一条可用音轨，音质不可用时会降级。字幕会逐轨保存可用语言，弹幕按普通分段保存。未取得附加内容时仍会保留音视频。下载平台为当前账号提供的可用版本。仅缓存你有权离线观看的内容。已完成文件在此设备的账号间共用。")
                    }
                    if items.count > 1 {
                        Section {
                            HStack {
                                Button("全选未下载") { selection = selectable }
                                Spacer()
                                Button("反选") { selection = selectable.subtracting(selection) }
                                Spacer()
                                Button("清空") { selection = [] }
                            }.buttonStyle(.borderless)
                        }
                    }
                    Section("选择分集") {
                        ForEach(items,id:\.key) { video in
                            let canAdd = selectable.contains(video.key)
                            Button {
                                if selection.contains(video.key) { selection.remove(video.key) } else { selection.insert(video.key) }
                            } label: {
                                HStack {
                                    Image(systemName:canAdd ? (selection.contains(video.key) ? "checkmark.circle.fill" : "circle") : "checkmark.square")
                                    VStack(alignment:.leading,spacing:6) {
                                        Text(video.title).lineLimit(3).foregroundStyle(.primary)
                                        Text(canAdd ? Format.clock(video.duration) : "已缓存或已加入队列").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }.disabled(!canAdd)
                        }
                    }
                }
            }.navigationTitle("离线缓存")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { close() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("加入 \(count) 项") {
                            guard let pickerScope,pickerScope.accepts(library.historyScope,loggedIn:library.account?.id),
                                  !library.privacy.locked else { close(); return }
                            if let request,request.owner != library.account?.id { close(); return }
                            let keys = selection.intersection(available)
                            var preferences = TrackPreference.saved()
                            preferences.audio = audio
                            var options = resources
                            options.preference = preferences
                            library.enqueueCache(items.filter { keys.contains($0.key) },quality:quality,resources:options)
                            close()
                        }.disabled(loading || count == 0)
                    }
                }
                .onAppear { if pickerScope == nil { pickerScope = library.historyScope } }
                .onChange(of:library.historyScope) { close() }
                .onChange(of:library.account?.id) { close() }
                .task(id:retry) {
                    if let request { await prepare(request) }
                    else if !prepared {
                        prepared = true
                        let preferred = UserDefaults.standard.integer(forKey:"quality")
                        if Pai.quality[preferred] != nil { quality = preferred }
                        if let preferredKey,available.contains(preferredKey) { selection = [preferredKey] }
                    }
                }
        }
    }

    private func prepare(_ batch:FeedCacheRequest) async {
        guard library.account?.id == batch.owner,!library.privacy.locked else { close(); return }
        loading = true
        defer { loading = false }
        let pending = batch.videos.filter { video in
            guard let reply = replies[video.bv] else { return true }
            return reply.issue != nil || reply.qualities.allSatisfy { Pai.quality[$0] == nil } || reply.parts.isEmpty
        }
        attempted = batch.videos.count - pending.count
        var completed = replies
        do {
            for first in stride(from:0,to:pending.count,by:4) {
                try Task.checkCancellation()
                guard library.account?.id == batch.owner,!library.privacy.locked else { close(); return }
                let groupItems = pending[first..<min(first+4,pending.count)]
                let output = try await withThrowingTaskGroup(of:FeedCacheRequest.Probe.self) { group in
                    for item in groupItems {
                        group.addTask { try await Service.shared.probeCache(item,owner:batch.owner) }
                    }
                    var results:[FeedCacheRequest.Probe] = []
                    for try await reply in group { results.append(reply) }
                    return results
                }
                try Task.checkCancellation()
                for reply in output { completed[reply.bv] = reply }
                attempted += output.count
                if output.contains(where:\.restricted) {
                    for item in pending.dropFirst(first+output.count) {
                        completed[item.bv] = .init(bv:item.bv,issue:"平台限制了请求，已停止读取，请稍后重试")
                    }
                    break
                }
            }
        } catch {
            if !Task.isCancelled { close() }
            return
        }
        guard !Task.isCancelled,library.account?.id == batch.owner,!library.privacy.locked else { return }
        let updated = batch.selection(completed)
        let known = Set(items.map(\.key))
        replies = completed
        items = updated.items
        problems = updated.failures
        if let preferred = updated.preferred {
            choices = updated.qualities
            if !prepared || !choices.contains(quality) { quality = preferred }
            prepared = true
        }
        let newKeys = Set(updated.items.map(\.key)).subtracting(known)
        selection = selection.union(newKeys).intersection(available)
    }
}

struct CacheQueue:View {
    @Environment(Library.self) private var library
    @AppStorage("cacheWifi") private var wifi = false
    @AppStorage("cacheParallel") private var parallel = 2
    @AppStorage("downloadSort") private var sortKey = "recent_first"
    @State private var confirm:CacheJob?
    @State private var query = ""
    @State private var filter = DownloadListFilterMode.all
    private var rows:[DownloadListRow] {
        DownloadList.rows(jobs:library.cacheJobs,stored:library.stored)
    }
    private var entries:[DownloadListEntry] {
        let sorted = DownloadList.filterAndSort(rows,query:query,order:DownloadListSortOrder.fromStorageKey(sortKey))
        return DownloadList.filterEntries(DownloadList.buildEntries(sorted,groupMultiPart:true),mode:filter,allRows:rows)
    }
    var body:some View {
        Section {
            Toggle("下载媒体文件时禁用蜂窝数据",isOn:$wifi)
            Stepper("并发任务 \(parallel)",value:$parallel,in:1...4)
            if !library.cacheJobs.isEmpty {
                HStack {
                    Button("全部暂停") { library.pauseAllCache() }
                    Spacer()
                    Button("恢复当前账号") {
                        for job in library.cacheJobs where job.owner == (library.account?.id ?? 0) && [.paused,.failed].contains(job.state) {
                            library.resumeCache(job.id)
                        }
                    }
                }.buttonStyle(.borderless)
            }
        } header: { Text("缓存设置") } footer: {
            Text("获取分集和播放地址仍可能使用蜂窝数据。更改网络和并发设置时会暂停队列。请在前台完成下载，关闭应用后可手动恢复，失败会按 30 秒与 60 秒自动重试两次。服务器不支持续传或资源发生变化时会重新下载。")
        }.onChange(of:wifi) { library.pauseAllCache() }.onChange(of:parallel) { library.pauseAllCache() }
        if !rows.isEmpty {
            Section {
                TextField("搜索标题、UP 主或 BV 号",text:$query)
                Picker("筛选",selection:$filter) {
                    ForEach(DownloadListFilterMode.allCases,id:\.self) { mode in Text(mode.label).tag(mode) }
                }
                Picker("排序",selection:$sortKey) {
                    ForEach(DownloadListSortOrder.allCases,id:\.self) { order in Text(order.label).tag(order.storageKey) }
                }
            }
            Section("下载列表 \(entries.count)") {
                ForEach(entries,id:\.key) { entry in
                    switch entry {
                    case .single(let row):
                        CacheRow(row:row,confirm:$confirm)
                    case .group(_,let title,let parts,_,_,let badge):
                        DisclosureGroup {
                            ForEach(parts,id:\.id) { row in CacheRow(row:row,confirm:$confirm) }
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Text(title).font(.subheadline.bold()).lineLimit(2)
                                Text("\(badge) · \(parts.count) 项").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.confirmationDialog("移除任务并清理已下载的分段？",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm = nil}}),presenting:confirm) { job in
                Button("移除",role:.destructive) { library.discardCache(job.id) }
            }
        }
    }
}

struct CacheRow:View {
    let row:DownloadListRow
    @Binding var confirm:CacheJob?
    @Environment(Library.self) private var library
    var body:some View {
        if let video = library.stored.first(where:{ $0.id == row.id }) {
            VStack(alignment:.leading,spacing:5) {
                VideoCard(item:video.item,compact:true,offline:true)
                Text(ByteCountFormatter.string(fromByteCount:video.bytes,countStyle:.file) + (video.resources?.summary ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }.swipeActions { Button("删除",role:.destructive) { library.removeDownload(video) } }
        } else if let job = library.cacheJobs.first(where:{ $0.id == row.id }) {
            jobRow(job)
        }
    }
    private func jobRow(_ job:CacheJob) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(job.item.title).font(.subheadline.bold()).lineLimit(2)
            HStack {
                Text(job.track)
                if job.total > 0 {
                    ProgressView(value:Double(job.offset),total:Double(job.total))
                    Text(ByteCountFormatter.string(fromByteCount:job.offset,countStyle:.file))
                }
            }.font(.caption)
            if !job.issue.isEmpty { Text(job.issue).font(.caption).foregroundStyle(.secondary) }
            HStack {
                switch job.state {
                case .active,.queued:
                    Text(job.state == .queued ? "等待中" : "缓存中")
                    if job.state == .queued { Button("优先") { library.resumeCache(job.id,first:true) } }
                    Button("暂停") { library.pauseCache(job.id) }
                case .paused,.failed:
                    Button(job.state == .paused ? "继续" : "重试") { library.resumeCache(job.id) }
                }
                Spacer()
                Button("移除",role:.destructive) { confirm = job }
            }.buttonStyle(.borderless).font(.footnote)
        }.disabled(library.discarding.contains(job.id))
    }
}
