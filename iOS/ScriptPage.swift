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

private struct ScriptItem: View {
    let script:PaiScript
    let item:Wire
    @State private var player = AVPlayer()
    @State private var selection: URL?
    @State private var error:String?
    @State private var playing = false
    @State private var bullets = BulletSnapshot()
    @State private var clock = 0.0
    private var streams:[(String,URL)] { PaiScript.streams(item) }
    var body: some View {
        List {
            if playing {
                ZStack {
                    VideoPlayer(player:player)
                    if !bullets.isEmpty { BulletOverlay(snapshot:bullets,time:clock) }
                }.aspectRatio(16/9,contentMode:.fit)
                if !script.manifest["danmakuFunctionName"].text.isEmpty && script.permissions.contains("DANMAKU_STREAM") {
                    Button("读取插件弹幕") { Task { await loadBullets() } }
                }
            }
            if !item["description"].text.isEmpty { Text(item["description"].text) }
            if !streams.isEmpty && script.permissions.contains("EXTERNAL_MEDIA_PLAYBACK") {
                Section("播放线路") {
                    ForEach(streams.indices,id:\.self) { idx in
                        Button { selection = streams[idx].1 } label: {
                            LabeledContent(streams[idx].0,value:streams[idx].1.host ?? "")
                        }
                    }
                }
            }
            if !item["link"].text.isEmpty && !script.manifest["detailFunctionName"].text.isEmpty {
                NavigationLink("读取更多详情") { ScriptPage(script:script,module:Wire(),link:item["link"].text) }
            }
            ForEach(item["childItems"].list.indices,id:\.self) { i in
                let child = item["childItems"].list[i]
                NavigationLink(child["title"].text.or("分集 \(i+1)")) { ScriptItem(script:script,item:child) }
            }
        }.navigationTitle(item["title"].text)
            .confirmationDialog("用系统播放器连接 \(selection?.host ?? "")？",isPresented:Binding(get:{selection != nil},set:{ if !$0 { selection = nil } }),titleVisibility:.visible,presenting:selection) { url in
                Button("播放") {
                    bullets = BulletSnapshot(); clock = 0
                    player.replaceCurrentItem(with:AVPlayerItem(url:url)); playing = true; player.play()
                }
            } message: { _ in Text("媒体服务器会收到播放请求和网络地址。") }
            .task(id:playing) {
                while playing && !Task.isCancelled {
                    if player.currentItem?.status == .failed { error = "外部媒体播放失败"; playing = false; break }
                    let now = player.currentTime().seconds
                    if now.isFinite { clock = now }
                    do { try await Task.sleep(for:.milliseconds(bullets.isEmpty ? 500 : 60)) } catch { return }
                }
            }
            .onDisappear { player.pause() }
            .problem($error)
    }
    private func loadBullets() async {
        do {
            let data = try await ScriptRuntime.call(script,name:script.manifest["danmakuFunctionName"].text,args:["title":item["title"].text])
            let rules = PaiRules.active(scope:"danmaku")
            let rows = data.list.prefix(10000).compactMap { row -> Bullet? in
                let text = String(row["text"].text.prefix(300))
                guard !text.isEmpty,row["timeMs"].int >= 0 else { return nil }
                let mode = row["mode"].text
                let token = row["color"].text
                let color = token.hasPrefix("#") ? Int(token.dropFirst(),radix:16) : Int(token)
                return rules.transform(Bullet(start:Double(row["timeMs"].int)/1000,mode:mode == "top" ? 5 : mode == "bottom" ? 4 : 1,
                                              color:(color ?? 0xffffff) & 0xffffff,text:text))
            }.sorted { $0.start < $1.start }
            bullets = BulletSnapshot(rows:rows)
        } catch { self.error = error.localizedDescription }
    }
}
