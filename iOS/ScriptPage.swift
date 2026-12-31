// GPL-3.0 · BiliPaiJsPluginContentScreen and ExternalMediaPlayerScreen
import SwiftUI
import AVKit

struct ScriptPage: View {
    let script:PaiScript
    let module:Wire
    var link:String? = nil
    @State private var values:[String:String] = [:]
    @State private var rows:[Wire] = []
    @State private var page = 1
    @State private var more = false
    @State private var busy = false
    @State private var error:String?
    @State private var grid = false
    @State private var cache = [String:(Date,Wire)]()
    @State private var loadKey = UUID()
    @State private var reset = true
    private var params:[Wire] { link == nil ? module["params"].list : [] }
    private var inputs:[Wire] { params.filter { !["page","offset"].contains($0["type"].text) } }
    var body: some View {
        ScrollView {
            LazyVStack(spacing:12) {
                if !inputs.isEmpty {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(inputs.indices,id:\.self) { i in field(inputs[i]) }
                        Button("重新查询") { request(true) }.buttonStyle(.borderedProminent)
                    }.disabled(busy)
                }
                if let error { Text(error).foregroundStyle(.red) }
                LazyVGrid(columns:grid ? [GridItem(.adaptive(minimum:136),spacing:12)] : [GridItem(.flexible())],spacing:12) {
                    ForEach(rows.indices,id:\.self) { i in
                        NavigationLink {
                            ScriptItem(script:script,item:rows[i])
                        } label: {
                            VStack(alignment:.leading,spacing:6) {
                                Text(rows[i]["title"].text.or("未命名")).font(.headline).lineLimit(3)
                                let detail = rows[i]["description"].text
                                if !detail.isEmpty { Text(detail).font(.caption).lineLimit(4).foregroundStyle(.secondary) }
                                Label(rows[i]["type"].text.or("媒体"),systemImage:"play.rectangle").font(.caption).foregroundStyle(.tint)
                            }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(Color.paper,in:.rect(cornerRadius:14))
                        }.buttonStyle(.plain)
                    }
                }
                if busy { ProgressView() }
                else if more && error == nil { Button("加载更多") { request(false) } }
                else if rows.isEmpty && error == nil { ContentUnavailableView("暂无内容",systemImage:"rectangle.stack") }
                if error != nil { Button("重试") { request(reset) } }
            }.padding(14)
        }.background(Color.canvas)
            .navigationTitle(link == nil ? module["title"].text : "详情")
            .toolbar {
                Button { grid.toggle() } label: { Image(systemName:grid ? "list.bullet" : "square.grid.2x2") }.accessibilityLabel("切换布局")
            }
            .onAppear { grid = module["layout"].text == "grid" }
            .task(id:loadKey) { if reset && rows.isEmpty || !reset || busy { await load() } }
    }

    @ViewBuilder private func field(_ arg:Wire) -> some View {
        let title = arg["title"].text.or(arg["name"].text)
        let name = arg["name"].text
        let options = arg["options"].list
        let value = Binding(get:{ values[name] ?? arg["defaultValue"].text.or(options.first?["value"].text ?? "") },
                            set:{ values[name] = $0; more = false })
        if options.isEmpty {
            TextField(title,text:value).textFieldStyle(.roundedBorder)
        } else {
            Picker(title,selection:value) {
                ForEach(options.indices,id:\.self) { i in
                    Text(options[i]["title"].text).tag(options[i]["value"].text)
                }
            }
        }
    }
    private func request(_ first:Bool) {
        guard !busy else { return }
        reset = first; busy = true; loadKey = UUID()
    }
    private func load() async {
        let current = loadKey
        busy = true; error = nil
        defer { if current == loadKey { busy = false } }
        let fn = link == nil ? module["functionName"].text : script.manifest["detailFunctionName"].text
        let args:[String:Any] = link.map { ["link":$0] } ?? PaiScript.parameters(params,values:values,page:reset ? 1 : page,offset:reset ? 0 : rows.count)
        let ttl = min(86400,link == nil ? module["cacheDuration"].int : (Int(script.manifest["detailCacheDuration"].text) ?? 60))
        do {
            let key = fn + String(decoding:try JSONSerialization.data(withJSONObject:args,options:.sortedKeys),as:UTF8.self)
            let result:Wire
            if let saved = cache[key], saved.0 > .now { result = saved.1 }
            else {
                result = try await ScriptRuntime.call(script,name:fn,args:args)
                guard result.isList else { throw Failure("模块必须返回媒体列表") }
                if ttl > 0 {
                    if cache.count >= 8 { cache.removeAll() }
                    cache[key] = (Date.now.addingTimeInterval(Double(ttl)),result)
                }
            }
            try Task.checkCancellation()
            var seen = Set((reset ? [] : rows).map { $0["id"].text })
            let fresh = result.list.filter { !$0["id"].text.isEmpty && seen.insert($0["id"].text).inserted }
            rows = (reset ? [] : rows) + fresh
            page = reset ? 2 : page + 1
            more = !fresh.isEmpty && params.contains { ["page","offset"].contains($0["type"].text) }
            reset = true
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct ScriptItem:View {
    let script:PaiScript
    let item:Wire
    private let groups:[ExternalMediaPolicy.Group]
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @State private var favoritesOnly = false
    @State private var shelf = ExternalMediaPolicy.Shelf()
    @State private var scope:HistoryScope?

    init(script:PaiScript,item:Wire) {
        self.script = script
        self.item = item
        groups = script.permissions.contains("EXTERNAL_MEDIA_PLAYBACK")
            ? ExternalMediaPolicy.groups(item,provider:script.storeKey) : []
    }

    private func refresh() {
        scope = library.historyScope
        shelf = hidden || library.privacy.locked ? .init() : ExternalMediaLibrary.read(library.historyScope)
        if hidden || library.privacy.locked { favoritesOnly = false }
    }
    private var showRecords:Bool {
        !hidden && !library.privacy.locked && scope == library.historyScope
    }
    @ViewBuilder private var guide:some View {
        let programs = item["epgList"].list
        if !programs.isEmpty {
            Section("节目单") {
                ForEach(programs.indices,id:\.self) { idx in
                    let row = programs[idx]
                    let times = [row["startTime"].text,row["endTime"].text].filter { !$0.isEmpty }
                    VStack(alignment:.leading,spacing:4) {
                        if row["isCurrent"].yes {
                            Label(row["title"].text,systemImage:"dot.radiowaves.left.and.right").foregroundStyle(.tint)
                        } else { Text(row["title"].text) }
                        if !times.isEmpty { Text(times.joined(separator:" – ")).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        } else if !item["epgNow"].text.isEmpty {
            LabeledContent("正在播放",value:item["epgNow"].text)
        }
    }
    @ViewBuilder private func episode(_ group:ExternalMediaPolicy.Group,_ index:Int) -> some View {
        let media = group.episodes[index]
        let saved = showRecords && shelf.favorite(media)
        if !favoritesOnly || !showRecords || saved {
            NavigationLink {
                ExternalMediaScene(items:group.episodes,start:index,script:script)
            } label: {
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Image(systemName:media.live ? "dot.radiowaves.left.and.right" : "play.circle")
                        Text(media.title).lineLimit(2)
                        if saved { Image(systemName:"star.fill").foregroundStyle(.orange) }
                    }
                    if showRecords,remember,let position = shelf.resume(media) {
                        Text("续播至 \(Int(min(position,Double(Int32.max)))) 秒").font(.caption).foregroundStyle(.secondary)
                    } else if media.streams.count > 1 {
                        Text("\(media.streams.count) 条线路").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    @ViewBuilder private func children(_ rows:[Wire],title:String) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows.indices,id:\.self) { i in
                    let child = rows[i]
                    NavigationLink(child["title"].text.or("分集 \(i+1)")) { ScriptItem(script:script,item:child) }
                }
            }
        }
    }
    var body:some View {
        List {
            if !item["description"].text.isEmpty { Text(item["description"].text) }
            if !item["authorName"].text.isEmpty { LabeledContent("作者",value:item["authorName"].text) }
            if !item["statusText"].text.isEmpty { Text(item["statusText"].text).foregroundStyle(.secondary) }
            guide
            if !groups.isEmpty,!library.privacy.locked {
                if showRecords { Toggle("仅看本机收藏",isOn:$favoritesOnly) }
                ForEach(groups.indices,id:\.self) { i in
                    let group = groups[i]
                    Section(group.title) {
                        ForEach(group.episodes.indices,id:\.self) { index in episode(group,index) }
                    }
                }
            }
            if !item["link"].text.isEmpty && !script.manifest["detailFunctionName"].text.isEmpty {
                NavigationLink("读取更多详情") { ScriptPage(script:script,module:Wire(),link:item["link"].text) }
            }
            children(item["childItems"].list,title:"分集详情")
            children(item["related"].list,title:"相关内容")
        }.navigationTitle(item["title"].text)
            .onAppear { refresh() }
            .onChange(of:library.historyScope) { refresh() }
            .onChange(of:library.privacy.locked) { refresh() }
            .onChange(of:hidden) { refresh() }
    }
}
