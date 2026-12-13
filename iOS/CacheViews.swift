// GPL-3.0 · BatchDownloadDialog, DownloadListScreen and DownloadPreferenceControls
import SwiftUI

struct CachePicker: View {
    let item:Media
    let parts:[Part]
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var selection = Set<String>()
    @State private var quality = 80
    @State private var audio = TrackPreference.saved().audio
    @State private var resources = CacheOptions()
    private var items:[Media] { CacheJob.candidates(item,parts:parts) }
    private var available:Set<String> {
        Set(items.map(\.key)).subtracting(library.downloading).subtracting(library.stored.map(\.id))
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Picker("优先画质",selection:$quality) {
                        ForEach(Pai.quality.keys.sorted(by:>),id:\.self) { id in Text(Pai.quality[id] ?? "").tag(id) }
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
                            Button("全选未下载") { selection = available }
                            Spacer()
                            Button("反选") { selection = available.subtracting(selection) }
                            Spacer()
                            Button("清空") { selection = [] }
                        }.buttonStyle(.borderless)
                    }
                }
                Section("选择分集") {
                    ForEach(items,id:\.key) { video in
                        let canAdd = available.contains(video.key)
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
            }.navigationTitle("离线缓存")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { close() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("加入 \(selection.intersection(available).count) 项") {
                            let keys = selection.intersection(available)
                            var preferences = TrackPreference.saved()
                            preferences.audio = audio
                            var options = resources
                            options.preference = preferences
                            library.enqueueCache(items.filter { keys.contains($0.key) },quality:quality,resources:options)
                            close()
                        }.disabled(selection.intersection(available).isEmpty)
                    }
                }
                .onAppear {
                    let preferred = UserDefaults.standard.integer(forKey:"quality")
                    if Pai.quality[preferred] != nil { quality = preferred }
                    if available.contains(item.key) { selection = [item.key] }
                }
        }
    }
}

struct CacheQueue:View {
    @Environment(Library.self) private var library
    @AppStorage("cacheWifi") private var wifi = false
    @AppStorage("cacheParallel") private var parallel = 2
    @State private var confirm:CacheJob?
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
            Text("获取分集和播放地址仍可能使用蜂窝数据。更改网络和并发设置时会暂停队列。请在前台完成下载，关闭应用后可手动恢复。服务器不支持续传或资源发生变化时会重新下载。")
        }.onChange(of:wifi) { library.pauseAllCache() }.onChange(of:parallel) { library.pauseAllCache() }
        if !library.cacheJobs.isEmpty {
            Section("缓存队列") {
                ForEach(library.cacheJobs) { job in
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
            }.confirmationDialog("移除任务并清理已下载的分段？",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm = nil}}),presenting:confirm) { job in
                Button("移除",role:.destructive) { library.discardCache(job.id) }
            }
        }
    }
}
