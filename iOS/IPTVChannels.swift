// GPL-3.0 · BpxIptvPlaylistImporter.loadChannelFeed, search and resolveMedia.
import SwiftUI

private struct IPTVChannelLogo:View {
    let address:URL?
    @State private var logo:CGImage?
    var body:some View {
        ZStack {
            RoundedRectangle(cornerRadius:8).fill(.secondary.opacity(0.1))
            if let logo { Image(decorative:logo,scale:1).resizable().scaledToFit() }
            else { Image(systemName:"tv").foregroundStyle(.secondary) }
        }
        .frame(width:48,height:36).clipShape(.rect(cornerRadius:8)).accessibilityHidden(true)
        .task(id:address) {
            logo = nil
            guard let address,let host = address.host,let domains = try? BpxImagePolicy.domains([host]),
                  let safe = BpxImagePolicy.url(address.absoluteString,allowed:domains) else { return }
            let image = try? await BpxImageFetch.thumbnail(safe,allowed:domains)
            if !Task.isCancelled { logo = image }
        }
    }
}

struct IPTVChannels:View {
    let store:IPTVStore
    let id:UUID
    @State private var loaded:IPTVStore.Opened?
    @State private var showingPartial = false
    @State private var pending:UUID?
    @State private var manual:Task<Void,Never>?
    @State private var keyword = ""
    @State private var group:String?
    @State private var starred = false
    @State private var logos = false
    @State private var message:String?
    @State private var playback:Queue?
    private struct Queue {
        let items:[ExternalMediaEntry]
        let index:Int
    }
    private var source:IPTVSource? { store.source(id) }
    private func refresh() {
        guard pending == nil,store.current else { return }
        manual?.cancel()
        manual = Task { await load(refresh:true) }
    }
    private func load(refresh:Bool) async {
        guard store.current,pending == nil,let source,refresh || loaded?.revision != source.revision else { return }
        let ticket = UUID()
        pending = ticket
        defer { if ticket == pending { pending = nil } }
        do {
            let value = try await store.playlist(source,refresh:refresh)
            guard !Task.isCancelled,ticket == pending,store.current,value.revision == self.source?.revision else { return }
            showingPartial = false
            loaded = value
            if let group,!value.list.groups.contains(group) { self.group = nil }
        } catch {
            if !Task.isCancelled,store.current,pending == ticket {
                message = (error as? Failure)?.message ?? "无法打开直播源，请尝试重新读取。"
            }
        }
    }
    private func play(_ channel:IPTVPolicy.Channel,rows:[IPTVPolicy.Channel],from row:IPTVSource) {
        guard store.current,source?.revision == row.revision,loaded?.revision == row.revision,
              let index = rows.firstIndex(where:{ $0.id == channel.id }),
              let agent = try? IPTVPolicy.agent(row.agent) else { return }
        let provider = "IPTV · " + row.name
        let items = rows.map { $0.entry(source:row.id,provider:provider,agent:agent,choices:row.preferredRoutes) }
        playback = Queue(items:items,index:index)
    }
    private func prefer(_ route:IPTVPolicy.Route?,row:IPTVPolicy.Channel,source:IPTVSource) {
        guard store.current,loaded?.revision == source.revision else { return }
        do { try store.prefer(route,channel:row,source:source) }
        catch { message = (error as? Failure)?.message ?? "未能保存首选线路。" }
    }
    private func routePicker(_ row:IPTVPolicy.Channel,source:IPTVSource,choice:Int?) -> some View {
        Menu {
            Section("首选线路") {
                Button { prefer(nil,row:row,source:source) } label: {
                    if source.preferredRoutes?[row.id] == nil { Label("跟随列表顺序",systemImage:"checkmark") }
                    else { Text("跟随列表顺序") }
                }
                ForEach(Array(row.streams.enumerated()),id:\.offset) { index,route in
                    let label = route.title(index) + " · " + (route.url.host ?? "")
                    Button { prefer(route,row:row,source:source) } label: {
                        if choice == index { Label(label,systemImage:"checkmark") }
                        else { Text(verbatim:label) }
                    }
                }
            }
        } label: {
            Image(systemName:"arrow.triangle.branch").frame(width:40,height:44)
        }.buttonStyle(.borderless).accessibilityLabel("选择首选线路")
    }
    private func line(_ row:IPTVPolicy.Channel,rows:[IPTVPolicy.Channel],source:IPTVSource) -> some View {
        let saved = source.favorites.contains(row.id)
        let chosen = row.preferred(source.preferredRoutes)
        let hasPreference = source.preferredRoutes?[row.id] != nil
        return HStack {
            Button { play(row,rows:rows,from:source) } label: {
                HStack(spacing:12) {
                    IPTVChannelLogo(address:logos && store.current ? row.logo : nil)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:row.name).font(.body.weight(.medium)).lineLimit(2)
                        Text(verbatim:row.subtitle).font(.caption).foregroundStyle(.secondary)
                        if let chosen {
                            Text(verbatim:"首选" + row.streams[chosen].title(chosen)).font(.caption2).foregroundStyle(.tint)
                        } else if hasPreference {
                            Text("首选线路暂缺，改用列表顺序").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                    Spacer(minLength:4)
                    Image(systemName:"play.fill").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if row.streams.count > 1 || hasPreference { routePicker(row,source:source,choice:chosen) }
            Button {
                do { try store.favorite(row.id,source:source,enabled:!saved) }
                catch { message = (error as? Failure)?.message ?? "无法保存收藏。" }
            } label: {
                Image(systemName:saved ? "star.fill" : "star")
                    .foregroundStyle(saved ? Color.orange : Color.secondary).frame(width:44,height:44)
            }.buttonStyle(.plain).accessibilityLabel(saved ? "取消收藏" : "收藏频道")
        }
    }
    @ViewBuilder private func recovery(_ result:IPTVStore.Opened,source:IPTVSource) -> some View {
        if let warning = result.warning {
            Section {
                if !showingPartial { Text(verbatim:warning).font(.caption).foregroundStyle(.orange) }
                if result.usingSaved && !showingPartial {
                    Text("正在使用 \(source.updated.formatted(date:.abbreviated,time:.shortened)) 保存的频道列表，部分线路可能已失效。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let partial = result.partial {
                    if showingPartial { Text("仅本次使用部分更新，未替换已保存的版本。").font(.caption) }
                    Button(showingPartial ? "返回上次列表" : "本次使用部分更新（\(partial.channels.count) 个频道）") {
                        showingPartial.toggle()
                        let next = showingPartial ? partial : result.list
                        if let group,!next.groups.contains(group) { self.group = nil }
                    }.disabled(pending != nil)
                }
                Button("重试更新",systemImage:"arrow.clockwise",action:refresh).disabled(pending != nil)
            }
        }
    }
    private func contents(_ result:IPTVStore.Opened,source:IPTVSource) -> some View {
        let value = showingPartial ? (result.partial ?? result.list) : result.list
        let text = keyword.trimmed
        let rows = value.channels.filter { $0.matches(text,group:group,favorites:starred ? source.favorites : nil) }
        let missing = value.absentFavorites(source.favorites)
        return List {
            recovery(result,source:source)
            Section {
                Picker("分组",selection:$group) {
                    Text("全部分组").tag(nil as String?)
                    ForEach(value.groups,id:\.self) { title in Text(verbatim:title).tag(Optional(title)) }
                }
                Toggle("仅看收藏",isOn:$starred)
                if missing > 0 {
                    Text("有 \(missing) 个收藏频道暂未列出。同组同名频道恢复时会重新出现。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(value.warnings,id:\.self) { warning in Text(verbatim:warning).font(.caption).foregroundStyle(.orange) }
                if pending != nil { ProgressView("正在更新直播源…") }
            }
            Section("频道 · \(rows.count)") {
                if rows.isEmpty {
                    ContentUnavailableView("没有匹配的频道",systemImage:"tv",
                        description:Text("换个关键词或分组，或关闭仅看收藏。"))
                }
                ForEach(rows) { row in line(row,rows:rows,source:source) }
            }
        }
        .refreshable { if source.subscription != nil { await load(refresh:true) } }
        .searchable(text:$keyword,prompt:"搜索频道名或分组")
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Menu {
                    if source.subscription != nil {
                        Button("立即刷新",systemImage:"arrow.clockwise",action:refresh)
                            .disabled(pending != nil)
                    }
                    Toggle("允许加载第三方 HTTPS 台标",isOn:$logos)
                } label: { Label("频道选项",systemImage:"ellipsis.circle") }
            }
        }
    }
    var body:some View {
        Group {
            if !store.current || source == nil { ContentUnavailableView("直播源已失效",systemImage:"lock") }
            else if let loaded,let source,loaded.revision == source.revision { contents(loaded,source:source) }
            else if pending != nil { ProgressView("正在打开频道列表…") }
            else { Button("重新读取直播源",action:refresh) }
        }
        .task(id:id) { await load(refresh:false) }
        .onDisappear { manual?.cancel(); manual = nil }
        .navigationTitle(source?.name ?? "直播频道")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented:Binding(get:{ playback != nil },set:{ if !$0 { playback = nil } })) {
            if let playback,store.current {
                ExternalMediaScene(items:playback.items,start:playback.index)
            }
        }
        .problem($message)
    }
}
