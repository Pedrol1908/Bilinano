// GPL-3.0 · ExternalMediaPlayerScreen and BpxExternalMediaStore.
import SwiftUI
import AVKit

@MainActor enum ExternalMediaLibrary {
    private static func file(_ scope:HistoryScope) -> String {
        "external-media-\(scope.primary)-\(scope.history).json"
    }
    static func read(_ scope:HistoryScope) -> ExternalMediaPolicy.Shelf {
        (try? current(scope)) ?? .init()
    }
    static func current(_ scope:HistoryScope) throws -> ExternalMediaPolicy.Shelf {
        let url = LibraryFiles.folder.appendingPathComponent(file(scope))
        do {
            let data = try Data(contentsOf:url)
            let value = try JSONDecoder().decode(ExternalMediaPolicy.Shelf.self,from:data)
            guard value.favorites.count <= 200,value.history.count <= 200 else {
                throw Failure("外部媒体记录超出范围。")
            }
            return value
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .init()
        } catch {
            throw Failure("无法读取原有收藏和播放进度，已停止写入。请解锁设备后重试。")
        }
    }
    @discardableResult static func update(_ scope:HistoryScope,
        _ edit:(inout ExternalMediaPolicy.Shelf) throws -> Void) throws -> ExternalMediaPolicy.Shelf {
        // A second window may have saved other episodes after this one opened.
        var latest = try current(scope)
        try edit(&latest)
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
    @State private var inventory = UUID()
    @State private var previous:BpxMediaRoutePolicy.Previous?
    @State private var recovery:Recovery?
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
    @State private var resolvingIndex:Int?
    @State private var resolvingSelection:BpxMediaRoutePolicy.Selection?
    @State private var advance = true
    @State private var expanded = false
    @State private var orientation = ExternalMediaOrientation()
    @State private var chrome = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct Alternatives {
        let index:Int
        let media:ExternalMediaEntry
        let wanted:BpxMediaRoutePolicy.Selection
        let retries:Int
        let scope:HistoryScope
        let request,visit:UUID
    }
    // Failed resolution can belong to an episode which hasn't opened yet.
    // Keep the intended identity, never another copy of signed endpoints.
    private struct Recovery {
        let index:Int
        let identity:String
        let selected:BpxMediaRoutePolicy.Selection?
        let message:String
        let request,visit:UUID
        let scope:HistoryScope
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
    private var progressVisit:UUID? {
        guard valid,stream != nil else { return nil }
        return engine.continuity.progressVisit(visit,playing:engine.playing,live:isLive,
                                               remember:remember,privateMode:hidden)
    }
    private func save(finished:Bool = false) {
        guard let current,stream != nil,!isLive,remember,!hidden,valid else { return }
        let seconds = finished ? 0 : engine.resumePosition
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
        resolvingIndex = nil
        resolvingSelection = nil
        confirm = nil
        alternatives = nil
        recovery = nil
    }
    private func canResolve(_ item:ExternalMediaEntry) -> Bool {
        item.resolver?.valueMap != nil && access?.source.provider == item.provider &&
            access?.source.mounts.contains(where:{ $0.slot == "media.resolve" }) == true
    }
    private func stopped(_ row:Int,media:ExternalMediaEntry,selected:BpxMediaRoutePolicy.Selection?,message:String) {
        guard valid,let scope,items.indices.contains(row),items[row].identity == media.identity else { return }
        alternatives = nil
        recovery = Recovery(index:row,identity:media.identity,selected:selected,message:message,
                            request:requestID,visit:visit,scope:scope)
    }
    private func request(_ row:Int,route:Int? = nil,refresh:Bool = false,retries:Int = 0,manual:Bool = false,
                         restoring:BpxMediaRoutePolicy.Selection? = nil) {
        guard valid,phase == .active,items.indices.contains(row) else { return }
        guard engine.continuity.picture == .inline else {
            issue = "请先返回当前播放器再切换线路或分集。"
            return
        }
        let target = row == index ? (playingItem ?? items[row]) : items[row]
        if let access,access.source.provider != target.provider {
            issue = "当前来源与播放列表不一致，请返回来源重新打开。"
            return
        }
        if let route,!target.streams.indices.contains(route) { issue = "所选线路已变化，请重新选择。"; return }
        if let restoring,restoring.media != target.identity { return }
        cancelResolution()
        let explicit = restoring ?? (manual ? route.flatMap { BpxMediaRoutePolicy.Selection(target,index:$0) } :
            (row == index && (refresh || route == stream) ? chosen : nil))
        let desired = route ?? target.preferred
        let expired = target.streams.indices.contains(desired) && target.streams[desired].expired()
        if refresh || ((expired || target.initialRoute() == nil) && target.resolver != nil) {
            guard let input = target.resolver?.valueMap,let access,
                  let mount = access.source.mounts.first(where:{ $0.slot == "media.resolve" }) else {
                stopped(row,media:target,selected:explicit,message:"当前来源没有可用的线路解析入口，请返回来源更新。")
                return
            }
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
        resolvingIndex = row
        resolvingSelection = selected
        resolving = Task { @MainActor in
            defer {
                if requestID == token {
                    resolving = nil
                    resolvingIndex = nil
                    resolvingSelection = nil
                }
            }
            var count = attempt
            while !Task.isCancelled,requestID == token,generation == visit,valid,phase == .active {
                do {
                    let payload = try await access.call(mount,input:input,library:library) {
                        requestID == token && generation == visit && valid && phase == .active
                    }
                    guard !Task.isCancelled,requestID == token,generation == visit,valid,phase == .active else { return }
                    let result = try BpxMediaRoutePolicy.resolved(payload,for:media)
                    if let fallback = result.initialRoute() {
                        let matched = selected?.match(result)
                        if let selected,matched == nil,let scope {
                            // User-selected lines must not turn into another
                            // rendition merely because its old slot was reused.
                            alternatives = Alternatives(index:row,media:result,wanted:selected,retries:count,scope:scope,
                                                        request:token,visit:generation)
                            return
                        }
                        propose(row,target:result,route:matched ?? fallback,fresh:true,retries:count,
                                manual:selected != nil)
                        return
                    }
                    guard BpxMediaRoutePolicy.retry(media,attempts:count) else {
                        stopped(row,media:media,selected:selected,message:"来源连续返回过期线路，已停止自动更新。")
                        return
                    }
                    count += 1
                } catch is CancellationError { return }
                catch {
                    if requestID == token,generation == visit,!Task.isCancelled,valid,phase == .active {
                        let message:String
                        if error is BpxMediaPermissionError {
                            message = "请在来源设置中为「播放地址解析」授权订阅主机，再重新打开频道。"
                        } else if error is BpxMediaChannelChanged {
                            message = "直播列表已变化，请返回来源刷新后重新选台。"
                        } else {
                            message = "无法获取可用线路，请稍后重试或返回来源检查配置。"
                        }
                        stopped(row,media:media,selected:selected,message:message)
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
            let selection = manual ? route.flatMap { BpxMediaRoutePolicy.Selection(target,index:$0) } : nil
            stopped(row,media:target,selected:selection,message:"没有可用线路，请更新来源或选择其他线路。")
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
            let selected = action.manual ? BpxMediaRoutePolicy.Selection(action.media,index:action.stream) : nil
            guard let access,BpxMediaRoutePolicy.retry(action.media,attempts:action.retries),
                  let input = action.media.resolver?.valueMap,
                  let mount = access.source.mounts.first(where:{ $0.slot == "media.resolve" }) else {
                stopped(action.index,media:action.media,selected:selected,
                        message:"等待确认时线路再次过期，未连接媒体服务器。")
                return
            }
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
        let nextInventory = same && !action.fresh ? inventory : UUID()
        if !same { previous = nil }
        else if let current,let stream,
                let old = BpxMediaRoutePolicy.Previous(current,index:stream,inventory:inventory,advanced:engine.advanced),
                old.available(in:target,inventory:nextInventory) != action.stream {
            previous = old
        }
        inventory = nextInventory
        if !same { save(finished:engine.ended) }
        visit = UUID()
        chrome = true
        loading?.cancel()
        loading = nil
        issue = nil
        index = action.index
        playingItem = target
        chosen = action.manual ? BpxMediaRoutePolicy.Selection(target,index:action.stream) : nil
        alternatives = nil
        recovery = nil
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
        orientation.leave(engine.displayWindow)
        expanded = false
        list = false
        cancelResolution()
        playingItem = nil
        chosen = nil
        previous = nil
        inventory = UUID()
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
    private var window:ExternalMediaPolicy.Window? {
        guard valid,let current,stream != nil,engine.error == nil,alternatives == nil,recovery == nil else { return nil }
        return .init(visit:visit,entry:current,live:isLive,count:items.count,hidden:hidden)
    }
    private func accepts(_ shown:ExternalMediaPolicy.Window) -> Bool {
        shown.accepts(window,active:phase == .active,choosing:list || confirm != nil || resolving != nil ||
                      engine.continuity.picture != .inline)
    }
    private var controlsAvailable:Bool {
        valid && phase == .active && !list && confirm == nil && resolving == nil &&
        alternatives == nil && recovery == nil && engine.continuity.picture == .inline
    }
    private func togglePicture() {
        guard valid,phase == .active else { return }
        if engine.continuity.picture != .inline { engine.leavePicture(); return }
        guard controlsAvailable,window != nil else { return }
        chrome = true
        engine.requestPicture()
    }
    @ViewBuilder private var pictureButton:some View {
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let state = engine.continuity.picture
            let label = state == .inline ? "画中画" : state.presented ? "返回播放器" : "取消开启画中画"
            Button(label,systemImage:state.presented ? "pip.exit" : "pip.enter",action:togglePicture)
                .disabled(state == .inline && !controlsAvailable)
                .accessibilityIdentifier("external-picture")
        }
    }
    // A single attached layer survives both the full-window layout and PiP.
    private var video:some View {
        ZStack {
            ExternalVideoSurface(engine:engine,player:engine.player).allowsHitTesting(false)
            if engine.continuity.picture != .inline {
                VStack(spacing:12) {
                    if !engine.continuity.picture.presented { ProgressView().tint(.white) }
                    pictureButton
                }.frame(maxWidth:.infinity,maxHeight:.infinity).background(.black.opacity(0.72)).tint(.white)
            } else {
                if !tracks.empty {
                    TimelineView(.animation(minimumInterval:1.0/30,paused:!engine.playing || phase != .active)) { _ in
                        let seconds = engine.player.currentTime().seconds
                        ExternalMediaTrackOverlay(tracks:tracks,clock:seconds.isFinite ? seconds : engine.clock,
                                                  showBullets:bullets,caption:captions)
                            .environment(trackSession)
                    }.allowsHitTesting(false)
                }
                if engine.error == nil {
                    ExternalMediaChrome(engine:engine,visit:visit,live:isLive,tracks:tracks,
                        expanded:expanded,enabled:controlsAvailable,visible:$chrome,
                        toggleWindow:{ expanded.toggle() },valid:{ token in visit == token && controlsAvailable })
                }
                if engine.buffering {
                    ProgressView().tint(.white).offset(y:chrome ? -38 : 0).allowsHitTesting(false)
                }
            }
        }
    }
    @ViewBuilder private var screen:some View {
        if stream != nil {
            ZStack {
                if expanded { Color.black }
                else { Color.black.aspectRatio(16/9,contentMode:.fit) }
            }.overlay { video }.clipped()
        }
    }
    private func expandedBar(_ media:ExternalMediaEntry,_ shown:ExternalMediaPolicy.Window) -> some View {
        HStack(spacing:8) {
            Button { expanded = false } label: {
                Image(systemName:"arrow.down.right.and.arrow.up.left").frame(width:44,height:44)
            }
            .accessibilityLabel("退出窗口全屏")
            .accessibilityIdentifier("external-window-exit")
            .keyboardShortcut(.cancelAction)
            if shown.live { Text("直播").font(.caption.bold()).foregroundStyle(.red) }
            Text(verbatim:media.title).font(.subheadline.bold()).lineLimit(1)
                .frame(maxWidth:.infinity,alignment:.leading)
            if resolving != nil {
                Button("取消解析") { if visit == shown.visit { cancelResolution() } }
            } else {
                if shown.canFavorite {
                    let saved = shelf.favorite(media)
                    Button {
                        guard expanded,accepts(shown),shown.canFavorite,saved == shelf.favorite(media) else { return }
                        commit { $0.toggle(media) }
                    } label: {
                        Image(systemName:saved ? "star.fill" : "star")
                            .foregroundStyle(saved ? Color.yellow : Color.white).frame(width:44,height:44)
                    }
                    .accessibilityLabel(saved ? "取消本机收藏" : "本机收藏")
                }
                if shown.count > 1 {
                    Button(shown.live ? "换台" : "选集") {
                        guard expanded,accepts(shown) else { return }
                        list = true
                    }.fixedSize().frame(minWidth:44,minHeight:44)
                }
                Menu {
                    pictureButton
                    Toggle("后台继续播放",isOn:backgroundToggle)
                    if !tracks.bullets.isEmpty {
                        Button(bullets ? "隐藏弹幕" : "显示弹幕",systemImage:"text.bubble") {
                            guard expanded,accepts(shown) else { return }
                            bullets.toggle()
                        }
                    }
                    if shown.live {
                        Button("回到直播",systemImage:"dot.radiowaves.left.and.right") {
                            guard expanded,accepts(shown) else { return }
                            engine.jumpToLiveEdge()
                        }
                    } else {
                        ForEach(ExternalMediaPolicy.speeds,id:\.self) { rate in
                            Button(String(format:"%g×",rate),systemImage:engine.rate == rate ? "checkmark" : "speedometer") {
                                guard expanded,accepts(shown) else { return }
                                engine.speed(rate)
                            }
                        }
                    }
                    Button("线路与轨道设置",systemImage:"slider.horizontal.3") { expanded = false }
                } label: {
                    Image(systemName:"ellipsis.circle").frame(width:44,height:44)
                }.accessibilityLabel("更多播放选项")
            }
        }
        .padding(.horizontal,8).foregroundStyle(.white).tint(.white).background(.black)
    }
    private func selectReplacement(_ candidate:Alternatives,route:Int) {
        guard valid,phase == .active,requestID == candidate.request,visit == candidate.visit,
              scope == candidate.scope,alternatives?.request == candidate.request,
              items.indices.contains(candidate.index),items[candidate.index].identity == candidate.media.identity,
              candidate.media.streams.indices.contains(route),candidate.media.streams[route].valid else { return }
        guard !candidate.media.streams[route].expired() else {
            let selected = BpxMediaRoutePolicy.Selection(candidate.media,index:route)
            stopped(candidate.index,media:candidate.media,selected:selected,message:"所选新线路已过期，请重新获取。")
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
                Text(verbatim:candidate.media.title).font(.headline)
                Text("没有找到与手选线路和音轨完全匹配的结果，请重新选择。").font(.footnote)
                TimelineView(.periodic(from:.now,by:1)) { context in
                    VStack(alignment:.leading,spacing:12) {
                        if candidate.media.initialRoute(now:context.date) == nil {
                            Text("新线路也已过期，请重新获取。").foregroundStyle(.secondary)
                        }
                        ForEach(candidate.media.streams.indices,id:\.self) { i in
                            let route = candidate.media.streams[i]
                            if route.valid,!route.expired(context.date) {
                                Button { selectReplacement(candidate,route:i) } label: {
                                    routeDescription(route)
                                }.accessibilityIdentifier("external-media-renewed-route-\(i)")
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                Button("重新获取这些线路",systemImage:"arrow.clockwise") {
                    guard candidate.request == requestID,candidate.visit == visit,scope == candidate.scope,
                          alternatives?.request == candidate.request else { return }
                    request(candidate.index,refresh:true,restoring:candidate.wanted)
                }
                Button("取消更换",role:.cancel) {
                    if candidate.request == requestID { cancelResolution() }
                }
            } header: { Text("重新选择播放线路") }
        }
    }
    @ViewBuilder private var recoveryControls:some View {
        if let target = recovery,target.request == requestID,target.visit == visit,target.scope == scope,
           valid,items.indices.contains(target.index),items[target.index].identity == target.identity {
            let item = items[target.index]
            Section {
                Text(verbatim:item.title).font(.headline)
                Text(target.message).font(.footnote).foregroundStyle(.secondary)
                if canResolve(item) {
                    Button("重新获取此项线路",systemImage:"arrow.clockwise") {
                        guard recovery?.request == target.request,requestID == target.request,
                              visit == target.visit,scope == target.scope else { return }
                        request(target.index,refresh:true,restoring:target.selected)
                    }
                    .accessibilityIdentifier("external-media-retry-target")
                } else if let direct = item.initialRoute(),target.index != index {
                    Button("选择此项的其他可用线路",systemImage:"arrow.triangle.branch") {
                        guard recovery?.request == target.request,requestID == target.request,
                              visit == target.visit,scope == target.scope else { return }
                        request(target.index,route:direct,manual:true)
                    }
                } else if item.initialRoute() == nil {
                    Text("此来源无法在播放器内更新，请返回频道或详情页刷新。").font(.footnote)
                }
                Button("关闭提示",role:.cancel) {
                    if recovery?.request == target.request { cancelResolution() }
                }
            } header: { Text("线路未更新") }
        }
    }
    @ViewBuilder private func switches(_ media:ExternalMediaEntry,at date:Date) -> some View {
        let generation = visit
        if let stream {
            let back = previous?.available(in:media,inventory:inventory,now:date)
            let next = BpxMediaRoutePolicy.alternate(media,from:stream,now:date)
            if let back,back != stream {
                Button("返回上次可播线路 · \(media.streams[back].title)",systemImage:"arrow.uturn.backward") {
                    guard visit == generation,current?.identity == media.identity,self.stream == stream,
                          previous?.available(in:media,inventory:inventory) == back else {
                        issue = "上次线路已失效，请重新选择。"
                        return
                    }
                    request(index,route:back,manual:true)
                }.accessibilityIdentifier("external-media-return-route")
            }
            if let next,back != next {
                Button("切换备用线路 · \(media.streams[next].title)",systemImage:"arrow.triangle.branch") {
                    guard visit == generation,current?.identity == media.identity,self.stream == stream else { return }
                    request(index,route:next,manual:true)
                }.accessibilityIdentifier("external-media-alternate")
            } else if next == nil,engine.error != nil,back == nil || back == stream {
                Text("没有其他可用线路。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var backgroundToggle:Binding<Bool> {
        let ticket = visit
        return Binding(get:{ engine.continuity.background },set:{ value in
            guard ticket == visit,valid,phase == .active,stream != nil else { return }
            engine.setBackground(value)
        })
    }
    @ViewBuilder private var continuation:some View {
        if stream != nil {
            Section {
                Toggle("后台继续播放",isOn:backgroundToggle)
                    .accessibilityIdentifier("external-background-audio")
                HStack {
                    pictureButton
                    Spacer()
                    Button(engine.muted ? "取消静音" : "静音",systemImage:engine.muted ? "speaker.slash.fill" : "speaker.wave.2") {
                        if valid,phase == .active { engine.toggleMute() }
                    }.labelStyle(.iconOnly)
                    SystemRoutePicker(video:true).frame(width:44,height:44)
                }.buttonStyle(.borderless)
                if let text = engine.pictureNotice { Text(text).font(.footnote).foregroundStyle(.secondary) }
                if let text = engine.audioNotice { Text(text).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("仅本次播放页生效。开启后锁屏或切到其他应用仍播放声音，退出此页后停止。画中画由系统单独管理。")
            }
        }
    }
    @ViewBuilder private func controls(_ media:ExternalMediaEntry) -> some View {
        recoveryControls
        replacements
        Section {
            if resolving != nil {
                ProgressView("正在解析播放线路")
                Button("取消解析") { cancelResolution() }
            } else if media.resolver != nil,alternatives == nil,recovery == nil {
                if canResolve(media) {
                    Button("重新获取线路",systemImage:"arrow.clockwise") { request(index,refresh:true) }
                } else {
                    Text("此来源缺少媒体解析入口，请返回来源更新。").font(.footnote)
                }
            }
            if let message = engine.error {
                Text(message).foregroundStyle(.secondary)
                if resolving == nil,alternatives == nil,recovery == nil {
                    Button("重试当前线路") { request(index,route:stream,refresh:canResolve(media),manual:true) }
                }
            }
            if stream != nil,media.streams.count > 1,resolving == nil,alternatives == nil {
                if media.streams.contains(where:{ ($0.expiresAtMs ?? 0) > 0 }) {
                    TimelineView(.periodic(from:.now,by:1)) { context in
                        VStack(alignment:.leading,spacing:12) { switches(media,at:context.date) }
                            .buttonStyle(.borderless)
                    }
                } else { switches(media,at:.now) }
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
                if let next = ExternalMediaPolicy.next(count:items.count,current:index,live:isLive) {
                    let session = visit
                    Button("下一集",systemImage:"forward.end.fill") {
                        guard session == visit,next == ExternalMediaPolicy.next(count:items.count,current:index,live:isLive) else { return }
                        request(next)
                    }.disabled(resolving != nil).accessibilityIdentifier("external-media-next")
                }
                if !isLive { Toggle("自动播放下一集",isOn:$advance) }
            }
            if !media.provider.hasPrefix("IPTV · "),!hidden {
                let displayed = visit
                let saved = shelf.favorite(media)
                Button(saved ? "取消本机收藏" : "本机收藏",systemImage:saved ? "star.fill" : "star") {
                    guard displayed == visit,phase == .active,current?.identity == media.identity,
                          saved == shelf.favorite(media) else { return }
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
        Section {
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
                        if !route.valid { Text("不可用").font(.caption) }
                        else if route.expired() { Text(canResolve(media) ? "重新解析" : "已过期").font(.caption) }
                        else if stream == i { Image(systemName:"checkmark") }
                    }
                }.disabled((route.expired() && !canResolve(media)) || !route.valid)
            }
        } header: { Text("播放线路") }
        footer: {
            if media.streams.count > 1 { Text("在这里切换线路仅影响本次播放。") }
            if !canResolve(media),media.initialRoute() == nil {
                Text("此项暂无可用线路，请返回频道或详情页刷新。")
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
                    .overlay(alignment:.top) {
                        if expanded,engine.continuity.picture == .inline,let window,chrome || voiceOver || resolving != nil {
                            expandedBar(current,window)
                        }
                    }
                if !expanded {
                    List {
                        if !current.subtitle.isEmpty { Text(current.subtitle).lineLimit(5) }
                        controls(current)
                        continuation
                    }.disabled(engine.continuity.picture != .inline)
                }
            } else { ContentUnavailableView("暂无可播放内容",systemImage:"play.slash") }
        }
        .navigationTitle(current?.title ?? "外部媒体")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !expanded,engine.continuity.picture == .inline,let shown = window {
                ToolbarItem(placement:.topBarTrailing) {
                    Button("窗口全屏",systemImage:"arrow.up.left.and.arrow.down.right") {
                        guard accepts(shown) else { return }
                        expanded = true
                    }.disabled(resolving != nil).accessibilityIdentifier("external-window-expand")
                }
            }
        }
        .toolbar(expanded ? .hidden : .automatic,for:.navigationBar,.tabBar)
        .statusBarHidden(expanded)
        .persistentSystemOverlays(expanded ? .hidden : .automatic)
        .background { if expanded { Color.black.ignoresSafeArea() } }
        .onChange(of:expanded) {
            chrome = true
            if expanded,valid,phase == .active {
                orientation.enter(engine.displayWindow,picture:engine.continuity.picture)
            } else if !expanded {
                orientation.leave(engine.displayWindow)
            }
        }
        .onChange(of:window == nil) { _,unavailable in
            if unavailable { expanded = false }
        }
        .onChange(of:engine.pictureNotice) { if engine.pictureNotice != nil { expanded = false } }
        .onChange(of:engine.audioNotice) { if engine.audioNotice != nil { expanded = false } }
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
        }
        .task(id:progressVisit) { [token = progressVisit] in
            guard let token else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(ExternalPlaybackPolicy.progressInterval)) }
                catch { return }
                guard !Task.isCancelled,progressVisit == token else { return }
                save()
            }
        }
        .onChange(of:engine.ended) { _,ended in
            guard ended,valid else { return }
            save(finished:true)
            if advance,phase == .active,engine.continuity.picture == .inline,
               !list,confirm == nil,resolving == nil,alternatives == nil,recovery == nil,
               let next = ExternalMediaPolicy.next(count:items.count,current:index,live:isLive) { request(next) }
        }
        .onChange(of:engine.error) { _,error in
            guard error != nil,valid,phase == .active,!list,confirm == nil,resolving == nil,alternatives == nil,recovery == nil,
                  let current,BpxMediaRoutePolicy.retry(current,attempts:attempts) else { return }
            request(index,refresh:true,retries:attempts+1)
        }
        .onChange(of:sourceRevision) {
            if let access,!access.current(library) { retire(); close() }
        }
        .onChange(of:phase) {
            if phase != .active {
                save(finished:engine.ended)
                // Never let an in-flight lookup continue after focus loss.
                // Remember the pending episode, not its URLs or permission.
                if let row = resolvingIndex,items.indices.contains(row) {
                    let selection = resolvingSelection
                    cancelResolution()
                    stopped(row,media:items[row],selected:selection,message:"播放地址查询已中断，返回后可重新获取。")
                }
            }
            if phase == .active { engine.setSceneHidden(false) }
            if phase == .background {
                engine.setSceneHidden(true)
                if recovery == nil { cancelResolution() }
                trackSession.reset()
                if tracks.track(captions)?.remote != nil { captions = nil }
            }
        }
        .onChange(of:hidden) {
            if access != nil,hidden { retire(); close(); return }
            previous = nil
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
