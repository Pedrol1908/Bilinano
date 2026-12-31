// GPL-3.0 · ExternalMediaPlayerScreen and BpxExternalMediaStore.
import SwiftUI
import AVKit

@MainActor enum ExternalMediaLibrary {
    private static func file(_ scope:HistoryScope) -> String {
        "external-media-\(scope.primary)-\(scope.history).json"
    }
    static func read(_ scope:HistoryScope) -> ExternalMediaPolicy.Shelf {
        LibraryFiles.read(ExternalMediaPolicy.Shelf.self,name:file(scope)) ?? .init()
    }
    @discardableResult static func update(_ scope:HistoryScope,
        _ edit:(inout ExternalMediaPolicy.Shelf)->Void) throws -> ExternalMediaPolicy.Shelf {
        // A second window may have saved other episodes after this one opened.
        var latest = read(scope)
        edit(&latest)
        try LibraryFiles.write(latest,name:file(scope))
        return latest
    }
}

struct ExternalMediaScene:View {
    let items:[ExternalMediaEntry]
    var script:PaiScript?
    let access:BpxMediaAccess?
    @AppStorage(BpxMediaStore.revisionKey) private var sourceRevision = ""
    @State private var playingItem:ExternalMediaEntry?
    @State private var resolving:Task<Void,Never>?
    @State private var requestID = UUID()
    @State private var attempts = 0
    @State private var chosen:BpxMediaRoutePolicy.Selection?
    @State private var alternatives:Alternatives?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var close
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @State private var engine = ExternalMediaEngine()
    @State private var trackSession = ExternalMediaCaptionSession()
    @State private var shelf = ExternalMediaPolicy.Shelf()
    @State private var scope:HistoryScope?
    @State private var index:Int
    @State private var stream:Int?
    @State private var confirm:Choice?
    @State private var granted = Set<String>()
    @State private var issue:String?
    @State private var captions:Int?
    @State private var bullets = true
    @State private var tracks = ExternalMediaTracks(raw:Wire())
    @State private var loading:Task<Void,Never>?
    @State private var visit = UUID()
    @State private var list = false
    @State private var selectedEpisode:Int?
    @State private var favoritesOnly = false
    @State private var query = ""
    @State private var lastSaved:Double?
    @State private var didStart = false
    @State private var advance = true

    private struct Alternatives {
        let index:Int
        let media:ExternalMediaEntry
        let retries:Int
        let scope:HistoryScope
        let request,visit:UUID
    }
    private struct Choice:Identifiable {
        let id = UUID()
        let index,stream:Int
        let route:ExternalMediaRoute
        let media:ExternalMediaEntry
        let fresh:Bool
        let manual:Bool
        let retries:Int
        let request:UUID
        let scope:HistoryScope
        let visit:UUID
        var origins:Set<String> {
            Set(route.endpoints.compactMap { url -> String? in
                guard let host = url.host?.lowercased(),let scheme = url.scheme?.lowercased() else { return nil }
                return scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
            })
        }
    }
    init(items:[ExternalMediaEntry],start:Int,script:PaiScript? = nil,access:BpxMediaAccess? = nil) {
        self.items = items
        self.script = script
        self.access = access
        _index = State(initialValue:items.indices.contains(start) ? start : 0)
    }
    private var current:ExternalMediaEntry? { playingItem ?? (items.indices.contains(index) ? items[index] : nil) }
    private var isLive:Bool {
        guard let current else { return false }
        if let stream,current.streams.indices.contains(stream) { return current.live || current.streams[stream].live }
        return current.live
    }
    private var valid:Bool {
        scope == library.historyScope && !library.privacy.locked && !library.showLogin &&
            (access?.current(library) ?? true)
    }
    private func commit(_ change:(inout ExternalMediaPolicy.Shelf)->Void) {
        guard let scope,valid,!hidden else { return }
        do { shelf = try ExternalMediaLibrary.update(scope,change) }
        catch { issue = "无法保存外部媒体记录" }
    }
    private func save(finished:Bool = false) {
        guard let current,stream != nil,!isLive,remember,!hidden,valid else { return }
        let seconds = finished ? 0 : engine.clock
        // Opening a broken source must not wipe the last known good resume.
        guard finished || (engine.error == nil && seconds.isFinite && (seconds > 0 || lastSaved != nil)) else { return }
        if !finished,lastSaved == seconds { return }
        lastSaved = seconds
        commit { $0.remember(current,seconds:seconds,duration:engine.duration) }
    }
    private func cancelResolution() {
        requestID = UUID()
        resolving?.cancel()
        resolving = nil
        confirm = nil
        alternatives = nil
    }
    private func request(_ row:Int,route:Int? = nil,refresh:Bool = false,retries:Int = 0,manual:Bool = false) {
        guard valid,phase == .active,items.indices.contains(row) else { return }
        cancelResolution()
        let target = row == index ? (playingItem ?? items[row]) : items[row]
        if let access,access.source.provider != target.provider { return }
        if let route,!target.streams.indices.contains(route) { return }
        let explicit = manual ? route.flatMap { BpxMediaRoutePolicy.Selection(target,index:$0) } :
            (row == index && (refresh || route == stream) ? chosen : nil)
        let desired = route ?? target.preferred
        let expired = target.streams.indices.contains(desired) && target.streams[desired].expired()
        if refresh || expired || target.initialRoute() == nil,
           let input = target.resolver?.valueMap,let access,
           let mount = access.source.mounts.first(where:{ $0.slot == "media.resolve" }) {
            resolve(row,media:target,access:access,mount:mount,input:input,attempt:retries,selected:explicit)
            return
        }
        propose(row,target:target,route:route,fresh:false,retries:retries,manual:explicit != nil)
    }
    private func resolve(_ row:Int,media:ExternalMediaEntry,access:BpxMediaAccess,
                         mount:BpxMediaSource.Mount,input:[String:Any],attempt:Int,
                         selected:BpxMediaRoutePolicy.Selection?) {
        let token = requestID
        let generation = visit
        resolving = Task { @MainActor in
            defer { if requestID == token { resolving = nil } }
            var count = attempt
            while !Task.isCancelled,requestID == token,generation == visit,valid,phase == .active {
                do {
                    let payload = try await access.call(mount,input:input,library:library)
                    guard !Task.isCancelled,requestID == token,generation == visit,valid,phase == .active else { return }
                    let result = try BpxMediaRoutePolicy.resolved(payload,for:media)
                    if let fallback = result.initialRoute() {
                        let matched = selected?.match(result)
                        if selected != nil,matched == nil,let scope {
                            // User-selected lines must not turn into another
                            // rendition merely because its old slot was reused.
                            alternatives = Alternatives(index:row,media:result,retries:count,scope:scope,
                                                        request:token,visit:generation)
                            return
                        }
                        propose(row,target:result,route:matched ?? fallback,fresh:true,retries:count,
                                manual:selected != nil)
                        return
                    }
                    guard BpxMediaRoutePolicy.retry(media,attempts:count) else {
                        issue = "来源返回的播放线路已过期，请稍后重试"
                        return
                    }
                    count += 1
                } catch is CancellationError { return }
                catch {
                    if requestID == token,!Task.isCancelled,valid {
                        issue = (error as? Failure)?.message ?? "无法解析外部媒体，请稍后重试"
                    }
                    return
                }
            }
        }
    }
    private func propose(_ row:Int,target:ExternalMediaEntry,route:Int?,fresh:Bool,retries:Int,manual:Bool) {
        guard let scope,valid,phase == .active else { return }
        guard let choice = route ?? target.initialRoute(),target.streams.indices.contains(choice),
              target.streams[choice].valid,!target.streams[choice].expired() else {
            issue = "没有可用线路，请更新来源或选择其他线路"
            return
        }
        let action = Choice(index:row,stream:choice,route:target.streams[choice],media:target,
                            fresh:fresh,manual:manual,retries:retries,request:requestID,scope:scope,visit:visit)
        if !(fresh && manual),action.origins.isSubset(of:granted) { open(action) }
        else { confirm = action }
    }
    private func open(_ action:Choice) {
        guard valid,phase == .active,scope == action.scope,visit == action.visit,requestID == action.request,
              items.indices.contains(action.index),items[action.index].identity == action.media.identity,
              action.media.streams.indices.contains(action.stream),action.media.streams[action.stream] == action.route,
              action.route.valid else {
            issue = "来源或播放会话已变化，请重新选择"
            return
        }
        if action.route.expired() {
            // A consent dialog can outlive both signed track URLs.
            // Do not grant those origins or begin buffering stale media.
            guard let access,BpxMediaRoutePolicy.retry(action.media,attempts:action.retries),
                  let input = action.media.resolver?.valueMap,
                  let mount = access.source.mounts.first(where:{ $0.slot == "media.resolve" }) else {
                issue = "确认期间线路已过期，请重新获取"
                return
            }
            let selected = action.manual ? BpxMediaRoutePolicy.Selection(action.media,index:action.stream) : nil
            cancelResolution()
            resolve(action.index,media:action.media,access:access,mount:mount,input:input,
                    attempt:action.retries+1,selected:selected)
            return
        }
        let same = index == action.index && stream != nil
        let target = action.media
        let nextTracks = same && !action.fresh ? tracks : ExternalMediaTracks(raw:target.tracks)
        if let message = nextTracks.validationError { issue = message; return }
        granted.formUnion(action.origins)
        let live = target.live || action.route.live
        let speed = live ? 1 : engine.rate
        let saved = remember && !hidden ? shelf.resume(target) : nil
        let handoff = ExternalMediaPolicy.Handoff(same:same,wasLive:isLive,live:live,ended:engine.ended,
            position:engine.resumePosition,saved:saved,playing:engine.resumeIntent)
        let muted = same && engine.player.isMuted
        if !same { save(finished:engine.ended) }
        visit = UUID()
        loading?.cancel()
        loading = nil
        issue = nil
        index = action.index
        playingItem = target
        chosen = action.manual ? BpxMediaRoutePolicy.Selection(target,index:action.stream) : nil
        alternatives = nil
        attempts = action.retries
        stream = action.stream
        lastSaved = nil
        trackSession.reset()
        if !same || action.fresh {
            tracks = nextTracks
            captions = tracks.defaultCaption
            if !same { bullets = true }
        } else if tracks.track(captions)?.remote != nil {
            captions = nil
        }
        if handoff.autoplay {
            if let video = library.activeVideo,video.playing || video.tapPlaybackIntent { video.pause() }
            if library.listener.playing || library.listener.tapPlaybackIntent { library.listener.pause() }
        }
        engine.open(action.route,live:live,at:handoff.seconds,autoplay:handoff.autoplay,rate:speed,muted:muted)
    }
    private func retire() {
        cancelResolution()
        playingItem = nil
        chosen = nil
        visit = UUID()
        trackSession.reset()
        selectedEpisode = nil
        loading?.cancel()
        loading = nil
        confirm = nil
        granted.removeAll()
        engine.close()
        stream = nil
        didStart = false
    }
    private func loadDanmaku(_ script:PaiScript,_ media:ExternalMediaEntry) {
        guard loading == nil,valid,!hidden,script.permissions.contains("DANMAKU_STREAM") else { return }
        let token = visit
        loading = Task { @MainActor in
            defer { if token == visit { loading = nil } }
            do {
                let rows = try await ScriptRuntime.call(script,name:script.manifest["danmakuFunctionName"].text,
                                                        args:["title":media.title])
                guard !Task.isCancelled,token == visit,valid,!hidden else { return }
                var values = media.tracks.valueMap ?? [:]
                values["danmaku"] = rows.list.prefix(10_000).compactMap(\.valueMap)
                tracks = ExternalMediaTracks(raw:Wire(values))
                bullets = true
            } catch {
                if token == visit,!Task.isCancelled { issue = "扩展弹幕暂不可用" }
            }
        }
    }
    @ViewBuilder private var screen:some View {
        if stream != nil {
            ZStack {
                VideoPlayer(player:engine.player)
                if !tracks.empty {
                    TimelineView(.animation(minimumInterval:1.0/30,paused:!engine.playing || phase != .active)) { _ in
                        let seconds = engine.player.currentTime().seconds
                        ExternalMediaTrackOverlay(tracks:tracks,clock:seconds.isFinite ? seconds : engine.clock,
                                                  showBullets:bullets,caption:captions)
                    }.allowsHitTesting(false)
                }
                if engine.buffering { ProgressView().tint(.white).allowsHitTesting(false) }
            }.aspectRatio(16/9,contentMode:.fit).background(.black)
        }
    }
    private func selectReplacement(_ candidate:Alternatives,route:Int) {
        guard valid,phase == .active,requestID == candidate.request,visit == candidate.visit,
              scope == candidate.scope,alternatives?.request == candidate.request,
              items.indices.contains(candidate.index),items[candidate.index].identity == candidate.media.identity,
              candidate.media.streams.indices.contains(route),candidate.media.streams[route].valid else { return }
        guard !candidate.media.streams[route].expired() else {
            issue = "此线路也已过期，请重新获取线路"
            return
        }
        propose(candidate.index,target:candidate.media,route:route,fresh:true,retries:candidate.retries,manual:true)
    }
    private func routeDescription(_ route:ExternalMediaRoute) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(verbatim:route.title).lineLimit(2)
            let quality = route.quality == route.title ? "" : String(route.quality.prefix(48))
            let tags = [quality,route.audio == nil ? "" : "独立音轨",route.live ? "直播" : ""]
            if tags.contains(where:{ !$0.isEmpty }) {
                Text(verbatim:tags.filter { !$0.isEmpty }.joined(separator:" · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim:route.hosts.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var replacements:some View {
        if let candidate = alternatives,candidate.request == requestID,candidate.visit == visit,valid {
            Section {
                Text("没有找到与手选线路和音轨完全匹配的结果，请重新选择。").font(.footnote)
                ForEach(candidate.media.streams.indices,id:\.self) { i in
                    let route = candidate.media.streams[i]
                    if route.valid,!route.expired() {
                        Button { selectReplacement(candidate,route:i) } label: {
                            routeDescription(route)
                        }.accessibilityIdentifier("external-media-renewed-route-\(i)")
                    }
                }
                Button("取消更换",role:.cancel) {
                    if candidate.request == requestID { cancelResolution() }
                }
            } header: { Text("重新选择播放线路") }
        }
    }
    @ViewBuilder private func controls(_ media:ExternalMediaEntry) -> some View {
        replacements
        Section {
            if resolving != nil {
                ProgressView("正在解析播放线路")
                Button("取消解析") { cancelResolution() }
            } else if media.resolver != nil {
                Button("重新获取线路",systemImage:"arrow.clockwise") { request(index,refresh:true) }
            }
            if let message = engine.error {
                Text(message).foregroundStyle(.secondary)
                Button("重试当前线路") { request(index,route:stream,refresh:media.resolver != nil) }
            }
            if let notice = engine.restartNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if stream != nil {
                HStack {
                    Button(engine.wantsPlay ? "暂停" : "播放",systemImage:engine.wantsPlay ? "pause.fill" : "play.fill") {
                        if engine.wantsPlay { engine.pause() }
                        else if engine.ended { request(index,route:stream) }
                        else { engine.play() }
                    }.disabled(engine.error != nil)
                    Spacer()
                    if isLive {
                        Button("回到直播",systemImage:"dot.radiowaves.left.and.right") { engine.jumpToLiveEdge() }
                    } else {
                        Menu {
                            ForEach(ExternalMediaPolicy.speeds,id:\.self) { value in
                                Button(String(format:"%g×",value)) { engine.speed(value) }
                            }
                        } label: { Label(String(format:"%g×",engine.rate),systemImage:"speedometer") }
                    }
                }.buttonStyle(.borderless)
            }
            if items.count > 1 {
                Button(isLive ? "换台" : "选集",systemImage:"list.bullet") { list = true }
                if !isLive { Toggle("自动播放下一集",isOn:$advance) }
            }
            if !media.provider.hasPrefix("IPTV · "),!hidden {
                let saved = shelf.favorite(media)
                Button(saved ? "取消本机收藏" : "本机收藏",systemImage:saved ? "star.fill" : "star") {
                    commit { $0.toggle(media) }
                }
            }
            if let script,!hidden,stream != nil,script.permissions.contains("DANMAKU_STREAM"),
               !script.manifest["danmakuFunctionName"].text.isEmpty {
                Button(loading == nil ? "读取插件弹幕" : "读取中…") { loadDanmaku(script,media) }.disabled(loading != nil)
            }
        } header: { Text(media.provider.hasPrefix("IPTV · ") ? media.provider : "外部媒体") }
        if !tracks.empty,stream != nil {
            ExternalMediaTrackControls(tracks:tracks,showBullets:$bullets,caption:$captions,
                                       seek:isLive ? nil : { engine.seek($0) })
        }
        Section("播放线路") {
            let displayedVisit = visit
            ForEach(media.streams.indices,id:\.self) { i in
                let route = media.streams[i]
                Button {
                    guard displayedVisit == visit,current?.identity == media.identity else { return }
                    request(index,route:i,manual:true)
                } label: {
                    HStack {
                        routeDescription(route)
                        Spacer()
                        if route.expired() { Text(media.resolver == nil ? "已过期" : "重新解析").font(.caption) }
                        else if stream == i { Image(systemName:"checkmark") }
                    }
                }.disabled((route.expired() && media.resolver == nil) || !route.valid)
            }
        }
    }
    private var chooser:some View {
        NavigationStack {
            List {
                if !hidden,current?.provider.hasPrefix("IPTV · ") == false {
                    Toggle("仅看本机收藏",isOn:$favoritesOnly)
                }
                ForEach(items.indices,id:\.self) { i in
                    let row = items[i]
                    if (!favoritesOnly || hidden || shelf.favorite(row)) &&
                        (query.isEmpty || row.title.localizedCaseInsensitiveContains(query) ||
                         row.subtitle.localizedCaseInsensitiveContains(query)) {
                        Button {
                            selectedEpisode = i
                            list = false
                        } label: {
                            HStack {
                                Text(row.title).lineLimit(2)
                                if index == i { Spacer(); Image(systemName:"checkmark") }
                            }
                        }
                    }
                }
            }.searchable(text:$query,prompt:"搜索名称或分组")
                .navigationTitle(isLive ? "频道" : "选集")
                .toolbar { Button("完成") { list = false } }
        }
    }
    var body:some View {
        VStack(spacing:0) {
            if let current,!library.privacy.locked {
                screen
                List {
                    if !current.subtitle.isEmpty { Text(current.subtitle).lineLimit(5) }
                    controls(current)
                }
            } else { ContentUnavailableView("暂无可播放内容",systemImage:"play.slash") }
        }
        .navigationTitle(current?.title ?? "外部媒体")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented:$list,onDismiss:{
            guard let next = selectedEpisode else { return }
            selectedEpisode = nil
            request(next)
        }) { chooser }
        .environment(trackSession)
        .confirmationDialog("允许连接以下媒体服务器？",isPresented:Binding(get:{ confirm != nil },
            set:{ if !$0 { confirm = nil } }),titleVisibility:.visible,presenting:confirm) { action in
            Button("允许本次播放") { open(action) }
            Button("取消",role:.cancel) {}
        } message: { action in
            let prefix = action.route.audio == nil ? "" : "此线路包含独立音轨，画面和音频将分别读取。\n"
            Text(verbatim:prefix + action.origins.sorted().joined(separator:"\n") +
                "\n服务器将收到媒体请求和你的网络地址。其他来源会另行询问。")
        }
        .problem($issue)
        .task {
            guard !didStart,current != nil else { return }
            didStart = true
            scope = library.historyScope
            if !hidden { shelf = ExternalMediaLibrary.read(library.historyScope) }
            request(index)
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(10)) } catch { return }
                if phase == .active,engine.playing { save() }
            }
        }
        .onChange(of:engine.ended) { _,ended in
            guard ended,valid else { return }
            save(finished:true)
            if advance,phase == .active,!list,confirm == nil,resolving == nil,alternatives == nil,
               let next = ExternalMediaPolicy.next(count:items.count,current:index,live:isLive) { request(next) }
        }
        .onChange(of:engine.error) { _,error in
            guard error != nil,valid,phase == .active,!list,confirm == nil,resolving == nil,alternatives == nil,
                  let current,BpxMediaRoutePolicy.retry(current,attempts:attempts) else { return }
            request(index,refresh:true,retries:attempts+1)
        }
        .onChange(of:sourceRevision) {
            if let access,!access.current(library) { retire(); close() }
        }
        .onChange(of:phase) {
            if phase != .active { save(finished:engine.ended) }
            if phase == .background {
                cancelResolution()
                trackSession.reset()
                if tracks.track(captions)?.remote != nil { captions = nil }
            }
        }
        .onChange(of:hidden) {
            if access != nil,hidden { retire(); close(); return }
            loading?.cancel()
            trackSession.reset()
            if tracks.track(captions)?.remote != nil { captions = nil }
            if hidden { shelf = .init(); favoritesOnly = false }
            else if let scope,valid { shelf = ExternalMediaLibrary.read(scope) }
        }
        .onChange(of:library.historyScope) { retire(); close() }
        .onChange(of:library.showLogin) { if library.showLogin { retire(); close() } }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { retire(); close() } }
        .onDisappear { save(finished:engine.ended); retire() }
    }
}
