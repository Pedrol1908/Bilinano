// GPL-3.0 · BpxVideoDetailSlots, BpxSheetBlocks. Local, opt-in handlers only.
import SwiftUI

struct BpxPanelVisit:Identifiable {
    let id = UUID()
    let video:VideoSummaryPolicy.Visit?
    let script:BpxLocalTrack
    let revision:String
    var menu:BpxMenuInvocation?
    var rowOwner:HistoryScope?
    var playback:VideoNotePlayback.Session?
    var scope:HistoryScope? { video?.scope ?? rowOwner }
    var mount:BpxLocalTrack.Mount { menu == nil ? .detail : .action }
    @MainActor var authorized:Bool {
        BpxMenuPolicy.authorizes(script,menu:menu,revision:revision,
                                 liveRevision:BpxLocalTrackStore.revision,enabled:BpxLocalTrackStore.enabled)
    }
}

// The custom fullscreen overflow and AVKit menu both use PLAYER mounts.
// Pin the video, player session and route when the menu is created, but
// read the clock only when the viewer chooses a specific entry.
struct BpxPlayerActions {
    struct Panel:Identifiable {
        let id = UUID()
        let visit:VideoSummaryPolicy.Visit
        let playback:VideoNotePlayback.Session
        let authorization = VideoBookmarkPolicy.Authorization.live
        var extensionVisit:BpxPanelVisit?

        @MainActor func current(_ engine:Transport,_ library:Library) -> Bool {
            guard BookmarkAccess.available(visit,engine:engine,library:library),
                  engine.videoNoteSession(for:visit.item) == playback,
                  !UserDefaults.standard.bool(forKey:"privateMode") else { return false }
            if let extensionVisit { return extensionVisit.authorized }
            return authorization.allows(.live)
        }
        @MainActor @ViewBuilder func content(_ engine:Transport) -> some View {
            if let extensionVisit { BpxDetailPanel(visit:extensionVisit,engine:engine) }
            else { VideoBookmarkSheet(visit:visit,engine:engine,authorization:authorization,playback:playback) }
        }
    }
    enum Choice:Identifiable {
        case quick,bookmarks,handler(BpxLocalTrackStore.Shortcut)
        var id:String {
            switch self {
            case .quick:return "quick_bookmark"
            case .bookmarks:return "bookmarks"
            case .handler(let entry):return "handler/" + entry.id
            }
        }
        var title:String {
            switch self {
            case .quick:return "记书签（当前进度）"
            case .bookmarks:return "书签笔记"
            case .handler(let entry):return entry.title
            }
        }
        var icon:String {
            switch self {
            case .quick:return "bookmark.fill"
            case .bookmarks:return "book"
            case .handler:return "puzzlepiece.extension"
            }
        }
    }
    let visit:VideoSummaryPolicy.Visit
    let playback:VideoNotePlayback.Session
    let revision:String
    let choices:[Choice]
    let authorization:VideoBookmarkPolicy.Authorization

    @MainActor init?(_ engine:Transport,_ library:Library) {
        guard !UserDefaults.standard.bool(forKey:"privateMode"),library.activeVideo === engine,engine.ready,
              !engine.busy,!engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.storySwitching,engine.storyPrompt == nil,let source = engine.source,
              let token = engine.seat.detail,let visit = VideoSummaryPolicy.Visit(source,scope:library.historyScope,seat:token),
              BookmarkAccess.available(visit,engine:engine,library:library),
              let playback = engine.videoNoteSession(for:source) else { return nil }
        let grant = VideoBookmarkPolicy.Authorization.live
        var choices:[Choice] = grant.enabled ? [.quick,.bookmarks] : []
        choices += BpxLocalTrackStore.shortcuts(.player).map(Choice.handler)
        guard !choices.isEmpty else { return nil }
        self.visit = visit
        self.playback = playback
        self.choices = choices
        authorization = grant
        revision = BpxLocalTrackStore.revision
    }

    @MainActor func select(_ choice:Choice,engine:Transport,library:Library) -> Panel? {
        guard UIApplication.shared.applicationState == .active,let live = Self(engine,library),
              live.playback == playback,live.revision == revision,
              let accepted = live.choices.first(where:{ $0.id == choice.id }) else { return nil }
        let video = live.visit
        switch accepted {
        case .quick:
            guard authorization.allows(live.authorization) else { return nil }
            BookmarkAccess.mark(video,engine:engine,library:library,
                                tag:UserDefaults.standard.string(forKey:"bookmarks.tag") ?? "重点")
            return nil
        case .bookmarks:
            guard authorization.allows(live.authorization) else { return nil }
            return .init(visit:video,playback:playback)
        case .handler(let shortcut):
            guard let action = shortcut.action,action.target == .player else { return nil }
            let point = BookmarkAccess.point(video,engine:engine,library:library)
            if point == nil,shortcut.script.playbackPosition {
                engine.showFeedback(.message("当前无法获取视频位置。","exclamationmark.circle"))
                return nil
            }
            let call = BpxMenuInvocation(action:action,input:.video(video.item,target:.player),
                positionMS:point?.milliseconds,page:point?.page ?? 1,durationSec:point?.durationSec)
            let panel = BpxPanelVisit(video:video,script:shortcut.script,revision:revision,menu:call,playback:playback)
            return .init(visit:video,playback:playback,extensionVisit:panel)
        }
    }
}

struct BpxDetailPanel:View {
    typealias Policy = BpxDocumentPolicy
    let visit:BpxPanelVisit
    let engine:Transport?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privacy = false
    @State private var pages = Policy.Pages()
    @State private var summary:BpxSummaryRequest?
    private var document:Policy.Document? { pages.visible }
    private func goBack() {
        guard current,phase == .active,!callbacks.busy else { return }
        if pages.back() { problem = nil; output = nil; outputID = UUID() }
    }
    @State private var failure:String?
    @State private var retry = 0
    @State private var missingCaptions = false
    @State private var original:[String:Any] = [:]
    @State private var callbacks = BpxCallbackPolicy()
    @State private var pending:BpxCallbackPolicy.Ticket?
    @State private var problem:String?
    @State private var output:BpxMenuPolicy.Output?
    @State private var outputID = UUID()
    @State private var refreshedMenu:BpxMenuInvocation?
    @State private var notePreview:BpxMenuNotes.Preview?
    private var invocation:BpxMenuInvocation? { refreshedMenu ?? visit.menu }
    private var isTimeNote:Bool {
        invocation?.action.target == .player && BpxMenuNotes.edition(visit.script) == .bundled
    }
    @State private var focus:UUID?
    @State private var copied = false
    @State private var opened = false
    @State private var confirmingDisable = false
    @State private var closed = false
    @Environment(\.openURL) private var openURL

    private var current:Bool {
        guard !closed,!privacy,library.ready,!library.privacy.locked,!library.showLogin,
              revision == visit.revision,visit.authorized,
              visit.scope?.accepts(library.historyScope,loggedIn:library.account?.id) == true else { return false }
        if let video = visit.video {
            guard let engine,library.activeVideo === engine,engine.detailConfirmed,!engine.offline,!engine.live else { return false }
            if let playback = visit.playback,engine.videoNoteSession(for:video.item) != playback { return false }
            return video.owns(engine.source,seat:engine.seat.detail,scope:library.historyScope,loggedIn:library.account?.id)
        }
        guard engine == nil,let menu = visit.menu else { return false }
        return menu.input.belongsToRow && menu.action.target == menu.input.target
    }
    private var title:String {
        if let document,!document.title.isEmpty { return document.title }
        return visit.menu?.action.title ?? visit.script.panel?.name ?? visit.script.title
    }
    private func load() async {
        guard current,!Task.isCancelled,visit.menu != nil || visit.script.panel != nil else { return }
        output = nil
        notePreview = nil
        failure = nil
        pending = nil
        problem = nil
        callbacks.reset(owner:visit.id)
        original = [:]
        pages = Policy.Pages()
        missingCaptions = false
        var input:[String:Any] = [:]
        if let video = visit.video,let engine,visit.menu == nil {
            let item = video.item
            let page = VideoSummaryPolicy.Part(item.cid,in:engine.parts.map(\.id))
            let length = Int(exactly:engine.surfaceDuration.rounded(.up)) ?? 0
            input = ["bvid":item.bv,"aid":item.aid,"cid":item.cid,"title":item.title,
                                     "desc":item.details,"durationSec":length > 0 ? length : item.duration,
                                     "ownerName":item.name,"ownerMid":item.mid,"page":page.index + 1]
            if visit.menu == nil,visit.script.panel?.subtitles == true {
                // Exclude imported files, extension subtitles and account data.
                let session = engine.subtitles.identity
                if let track = engine.subtitles.tracks.first(where:{ track in
                    guard let url = track.url,track.file == nil else { return false }
                    return CaptionTrack.trusted(url)
                }) {
                    var rows = engine.subtitles.rows(track)
                    if rows.isEmpty { rows = (try? await Service.shared.captionLines(track)) ?? [] }
                    guard current,!Task.isCancelled else { return }
                    if session == engine.subtitles.identity,!rows.isEmpty { input["subtitles"] = Array(rows.prefix(320)) }
                }
                missingCaptions = input["subtitles"] == nil
            }
        }
        guard current,!Task.isCancelled else { return }
        do {
            if let invocation { notePreview = try BpxMenuNotes.preview(invocation,script:visit.script) }
            let result = try await invoke(input)
            guard current,!Task.isCancelled else { return }
            guard let map = result.valueMap else { throw Failure("面板未返回有效内容。") }
            try present(map)
            original = input
        } catch {
            guard current,!Task.isCancelled else { return }
            failure = (error as? Failure)?.message ?? "无法打开此扩展的面板。"
        }
    }
    private func invoke(_ input:[String:Any],ticket:BpxCallbackPolicy.Ticket? = nil) async throws -> Wire {
        let token = outputID
        let owner:@MainActor () -> HistoryScope? = {
            guard current,ticket.map({ callbacks.isCurrent($0,owner:visit.id) }) ?? true else { return nil }
            if !visit.script.httpDomains.isEmpty {
                guard visit.mount == .detail,visit.video != nil,phase == .active,
                      token == outputID,UIApplication.shared.applicationState == .active else { return nil }
            }
            return visit.scope
        }
        return try await ScriptRuntime.offlinePlayerTrack(visit.script,mount:visit.mount,input:input,
            budget:visit.mount.timeout,callback:ticket,menu:invocation,httpOwner:owner,owner:owner)
    }
    private func present(_ map:[String:Any]) throws {
        if visit.menu != nil {
            let result = try BpxMenuPolicy.decode(map,clipboardWrite:visit.script.clipboardWrite,
                                                  openExternalLink:visit.script.openExternalLink) {
                try Policy.decode($0,imageDomains:visit.script.imageDomains,
                                  clipboardWrite:visit.script.clipboardWrite,openExternalLink:visit.script.openExternalLink)
            }
            if let sheet = result.sheet { pages.show(sheet) }
            propose(result)
        } else {
            pages.show(try Policy.decode(map,imageDomains:visit.script.imageDomains,
                                         managedSummary:visit.script.managedSummary,
                                         clipboardWrite:visit.script.clipboardWrite,openExternalLink:visit.script.openExternalLink))
        }
    }
    private func propose(_ result:BpxMenuPolicy.Output) {
        outputID = UUID()
        output = result
        copied = false
        opened = false
    }
    private func refreshNote() {
        guard isTimeNote,current,phase == .active,!callbacks.busy,let invocation else { return }
        guard let engine,engine.ready,!engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.inPictureInPicture,!engine.requestingPicture,let source = engine.source,
              let next = BpxMenuNotes.recapture(invocation,script:visit.script,current:source,
                clock:engine.surfaceClock,parts:engine.parts.map(\.id),duration:engine.surfaceDuration) else {
            problem = "播放进度暂不可用，请等待播放器就绪后重试。"
            return
        }
        // A new tap supersedes the old proposal. Never copy again, even if
        // the user had already confirmed the preceding timestamp.
        refreshedMenu = next
        output = nil
        outputID = UUID()
        notePreview = nil
        failure = nil
        problem = nil
        retry += 1
    }
    @ViewBuilder private func timeButtons(_ seconds:Int,route:UUID?,token:UUID) -> some View {
        Button("取当前进度",systemImage:"arrow.clockwise") {
            if token == outputID { refreshNote() }
        }.accessibilityIdentifier("bpx-menu-notes-recapture")
        Button("回到摘录处",systemImage:"play.circle") {
            // Seek only to the host's captured time. No returned script
            // text or link is interpreted as a playback command.
            guard token == outputID,isTimeNote,let engine,route == engine.dlna.sessionID,
                  canSeek(Double(seconds)) else { return }
            engine.surfaceSeek(Double(seconds),session:route)
            close()
        }.disabled(!canSeek(Double(seconds))).accessibilityIdentifier("bpx-menu-notes-seek")
    }
    @ViewBuilder private func note(_ preview:BpxMenuNotes.Preview,text:String,token:UUID) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Group {
                switch preview {
                case .card:Label("视频标题与链接",systemImage:"play.rectangle")
                case .related:Label("推荐视频",systemImage:"rectangle.stack")
                case .quote:Label("带署名的评论",systemImage:"text.quote")
                case .time(let seconds,let page):
                    Label("第 \(page) P · \(VideoNote.stamp(seconds))",systemImage:"clock")
                }
            }.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Text(verbatim:text).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("bpx-menu-notes-preview")
            if case .time(let seconds,_) = preview,let engine {
                let route = engine.dlna.sessionID
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:18) { timeButtons(seconds,route:route,token:token) }
                    VStack(alignment:.leading,spacing:10) { timeButtons(seconds,route:route,token:token) }
                }.buttonStyle(.borderless).font(.subheadline)
            }
        }
    }
    @ViewBuilder private func proposal(_ value:BpxMenuPolicy.Output) -> some View {
        let token = outputID
        if let text = value.copyText {
            if let notePreview {
                note(notePreview,text:text,token:token)
            } else {
                DisclosureGroup("查看待复制的内容") {
                    Text(verbatim:text).font(.footnote).textSelection(.enabled)
                }
            }
            Button(copied ? "已复制到本机" : "确认复制到本机",systemImage:"doc.on.doc") {
                guard current,phase == .active,!copied,!callbacks.busy,token == outputID,visit.script.clipboardWrite else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                copied = true
            }.disabled(copied || callbacks.busy)
        }
        if let url = value.openUri {
            Text(verbatim:url.absoluteString).font(.caption).textSelection(.enabled)
            Button("打开 \(url.host ?? "外部链接")",systemImage:"safari") {
                guard current,phase == .active,!callbacks.busy,token == outputID,visit.script.openExternalLink,
                      BpxMenuPolicy.externalURL(url.absoluteString) == url else { return }
                openURL(url) { success in
                    Task { @MainActor in
                        guard current,token == outputID else { return }
                        opened = success
                        if !success { problem = "系统无法打开该链接。" }
                    }
                }
            }.disabled(callbacks.busy)
        }
        if (value.copyText == nil || copied) && (value.openUri == nil || opened),let message = value.message {
            Text(verbatim:message)
        } else if value.sheet == nil,value.copyText == nil,value.openUri == nil,value.message == nil {
            Text("此菜单没有返回可显示的内容。").foregroundStyle(.secondary)
        }
    }
    private func requestAction(_ row:Policy.Row) {
        guard current,phase == .active,!callbacks.busy else { return }
        var request:[String:Any] = [:]
        if let copy = row.copyText { request["copyText"] = copy }
        if let link = row.openUri { request["openUri"] = link }
        guard request.count == 1 else { return }
        do {
            problem = nil
            let result = try BpxMenuPolicy.decode(request,clipboardWrite:visit.script.clipboardWrite,
                                                  openExternalLink:visit.script.openExternalLink)
            notePreview = nil
            propose(result)
        } catch {
            problem = (error as? Failure)?.message ?? "此扩展未获准执行该操作。"
        }
    }
    private func start(_ row:Policy.Row) {
        guard current,phase == .active,!callbacks.busy,let action = row.callbackAction else { return }
        problem = nil
        do {
            pending = try callbacks.begin(owner:visit.id,action:action,payload:row.callbackPayload)
            output = nil
            outputID = UUID()
        } catch { problem = error.localizedDescription }
    }
    private func respond(_ ticket:BpxCallbackPolicy.Ticket) async {
        guard current,callbacks.isCurrent(ticket,owner:visit.id),!Task.isCancelled else { return }
        defer {
            if callbacks.finish(ticket,owner:visit.id) { pending = nil }
        }
        do {
            let result = try await invoke(original,ticket:ticket)
            guard current,callbacks.isCurrent(ticket,owner:visit.id),!Task.isCancelled else { return }
            guard let map = result.valueMap else { throw Failure("面板未返回有效内容。") }
            try present(map)
        } catch {
            guard current,callbacks.isCurrent(ticket,owner:visit.id),!Task.isCancelled else { return }
            problem = (error as? Failure)?.message ?? "本次操作没有完成，可在原面板重试。"
        }
    }
    private func cancelTurn() {
        if let pending { _ = callbacks.cancel(pending) }
        pending = nil
    }
    private func disable() {
        guard current,phase == .active else { return }
        do {
            let rows = try BpxLocalTrackStore.installed()
            guard let row = rows.first(where:{ $0.enabled && $0.id == visit.script.id &&
                                                $0.script.digest == visit.script.digest }),
                  visit.revision == BpxLocalTrackStore.revision else { close(); return }
            if let events = try BpxLocalTrackStore.change(row,enabled:false) {
                BpxLifecycleHost.changed(row.script,events:events,library:library,resetSequence:false)
            }
            close()
        } catch {
            if current { problem = (error as? Failure)?.message ?? "未能停用扩展，请在设置中重试。" }
            else { close() }
        }
    }
    private func clearPanel() {
        closed = true
        summary = nil
        confirmingDisable = false
        callbacks.cancel()
        pending = nil
        original = [:]
        pages = Policy.Pages()
        notePreview = nil
        refreshedMenu = nil
        output = nil
        outputID = UUID()
        copied = false
        opened = false
        focus = nil
        problem = nil
        failure = nil
    }
    private func close() {
        guard !closed else { return }
        clearPanel()
        dismiss()
    }
    private func canSeek(_ time:Double) -> Bool {
        guard let engine,visit.video != nil else { return false }
        return current && phase == .active && !callbacks.busy && engine.surfaceSeekable && !engine.storySwitching &&
            !engine.controlsLocked && engine.storyPrompt == nil && time.isFinite && time >= 0 &&
            engine.surfaceDuration.isFinite && time < engine.surfaceDuration
    }
    @ViewBuilder private func entry(_ row:Policy.Row) -> some View {
        if row.imageCard {
            BpxImageRow(row:row,allowed:visit.script.imageDomains,active:current && phase == .active)
        } else { ordinaryEntry(row) }
    }
    private func ordinaryEntry(_ row:Policy.Row) -> some View {
        VStack(alignment:.leading,spacing:4) {
            if !row.title.isEmpty { Text(verbatim:row.title).fontWeight(.medium) }
            if !row.subtitle.isEmpty { Text(verbatim:row.subtitle).foregroundStyle(.secondary) }
            if !row.badge.isEmpty || !row.meta.isEmpty {
                Text(verbatim:[row.badge,row.meta].filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption)
            }
        }
    }
    private func table(_ block:Policy.Block) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:10) {
                if !block.headers.isEmpty {
                    GridRow {
                        ForEach(block.headers.indices,id:\.self) { index in
                            Text(verbatim:block.headers[index]).fontWeight(.semibold).frame(maxWidth:210,alignment:.leading)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ForEach(block.rows) { row in
                    GridRow {
                        ForEach(row.cells.indices,id:\.self) { index in
                            Text(verbatim:row.cells[index]).frame(maxWidth:210,alignment:.leading)
                        }
                    }
                }
            }.font(.subheadline).textSelection(.enabled)
        }
    }
    @ViewBuilder private func blockContent(_ block:Policy.Block) -> some View {
        if let window = block.summary,let video = visit.video,let engine,visit.menu == nil,visit.script.managedSummary {
            Label("应用托管的字幕摘要",systemImage:"text.quote").font(.headline)
            Text(verbatim:window.label).monospacedDigit()
            Text("查看要发送的标题和平台字幕，确认后才会联系你的模型服务。").font(.footnote)
            Button("查看区间和授权") {
                guard current,phase == .active,!callbacks.busy,summary == nil,
                      document?.blocks.contains(block) == true,
                      let session = engine.videoNoteSession(for:video.item) else { return }
                summary = BpxSummaryRequest(window:window,video:video,session:session,
                                            block:block.id,captions:engine.subtitles.identity)
            }.disabled(callbacks.busy).accessibilityIdentifier("bpx-summary-review")
        }
        if !block.content.isEmpty {
            if block.type == "callout" {
                Label { Text(verbatim:block.content) } icon: { Image(systemName:"lightbulb") }
            } else if block.type == "notice" {
                Text(verbatim:block.content).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(verbatim:block.content).textSelection(.enabled)
            }
        }
        if let form = block.form {
            let depth = pages.history.count
            let identity = BpxSheetForm.Identity(owner:visit.id,depth:depth,block:block.id,
                                                  action:form.callbackAction,fields:form.fields)
            BpxSheetForm(form:form,enabled:current && phase == .active && !callbacks.busy && !callbacks.exhausted) { action,payload in
                guard current,phase == .active,!callbacks.busy,!callbacks.exhausted,
                      pages.history.count == depth,document?.blocks.contains(block) == true,
                      action == form.callbackAction else { return }
                var request = Policy.Row(id:block.id)
                request.callbackAction = action
                request.callbackPayload = payload
                start(request)
            }.id(identity)
        } else if block.type == "table" { table(block) }
        else {
            ForEach(block.rows) { row in
                if let engine,let time = row.seekSec,let second = Int(exactly:time.rounded(.down)) {
                    let route = engine.dlna.sessionID
                    Button {
                        guard canSeek(time),route == engine.dlna.sessionID else { return }
                        engine.surfaceSeek(time,session:route)
                        close()
                    } label: {
                        HStack {
                            Label(VideoNote.stamp(second),systemImage:"play.circle")
                                .font(.subheadline.monospacedDigit())
                            entry(row).foregroundStyle(.primary)
                        }
                    }.disabled(!canSeek(time))
                } else if row.back {
                    Button { goBack() } label: {
                        HStack { Image(systemName:"chevron.left"); entry(row) }
                    }.disabled(callbacks.busy || !pages.canReturn)
                } else if row.copyText != nil || row.openUri != nil {
                    let token = outputID
                    Button {
                        guard token == outputID,document?.blocks.contains(block) == true else { return }
                        requestAction(row)
                    } label: {
                        HStack {
                            entry(row)
                            Spacer()
                            Image(systemName:row.copyText == nil ? "arrow.up.right.square" : "doc.on.doc")
                        }
                    }.disabled(callbacks.busy)
                } else if row.callbackAction != nil {
                    Button { start(row) } label: {
                        HStack {
                            entry(row)
                            Spacer()
                            Image(systemName:"chevron.right").font(.caption)
                        }
                    }.disabled(callbacks.busy || callbacks.exhausted)
                } else { entry(row).textSelection(.enabled) }
            }
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if current {
                    Section {
                        Label(visit.script.title,systemImage:"puzzlepiece.extension")
                        if !visit.script.httpDomains.isEmpty,
                           let access = try? BpxLocalTrackStore.httpAccess(for:visit.script,mount:visit.mount) {
                            Text("已允许只读查询。以下主机可以看到你的网络地址和查询内容。").font(.footnote)
                            Text(verbatim:access.domains.sorted().joined(separator:"、")).font(.footnote.monospaced())
                        }
                        if missingCaptions { Text("没有读取到可用的公开视频字幕。").font(.footnote) }
                        Button("停用此扩展",role:.destructive) {
                            guard current,phase == .active else { return }
                            confirmingDisable = true
                        }
                        .accessibilityIdentifier("bpx-panel-disable")
                        .confirmationDialog("在这台设备上停用「\(visit.script.title)」？",
                                            isPresented:$confirmingDisable,titleVisibility:.visible) {
                            Button("停用并关闭面板",role:.destructive) { disable() }
                            Button("取消",role:.cancel) {}
                        } message: {
                            Text("将停用该扩展的所有入口，保留本机数据和设置。已复制的内容不受影响。可在扩展设置中重新开启。")
                        }
                    } footer: { Text("此面板来自本机扩展。应用按授权获取图片，复制与打开外部链接需单独确认。") }
                    if callbacks.busy {
                        HStack {
                            ProgressView("更新面板中")
                            Spacer()
                            Button("取消") { cancelTurn() }.buttonStyle(.borderless)
                        }
                    } else if callbacks.exhausted {
                        Text("已达到本次 12 轮交互上限。重新打开面板后可继续。").font(.footnote)
                    }
                    if let output { proposal(output).id(outputID).listRowSeparator(.hidden) }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                    if let failure {
                        Text(failure).foregroundStyle(.secondary)
                        if isTimeNote {
                            Button("重新读取当前时间点",action:refreshNote)
                        } else { Button("重试") { retry += 1 } }
                    } else if let document {
                        if document.blocks.isEmpty { Text("扩展没有提供可显示的内容。") }
                        ForEach(document.blocks) { block in
                            Section { blockContent(block) } header: {
                                if !block.title.isEmpty { Text(verbatim:block.title).textCase(nil) }
                            }
                        }
                    } else if output == nil { ProgressView("读取面板中") }
                }
            }
            .scrollPosition(id:$focus,anchor:.top)
            .onChange(of:outputID) { if output != nil { focus = outputID } }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if pages.canReturn {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("上一页",systemImage:"chevron.left",action:goBack).disabled(callbacks.busy)
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("完成") { close() } }
            }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .sheet(item:$summary) { request in
            if let engine {
                BpxManagedSummary(request:request,visit:visit,engine:engine,owner:{
                    current && summary?.id == request.id && !callbacks.busy &&
                        document?.blocks.contains(where:{ $0.id == request.block && $0.summary == request.window }) == true
                },seek:{ time in
                    guard summary?.id == request.id,canSeek(time),
                          engine.videoNoteSession(for:request.video.item) == request.session else { return }
                    engine.surfaceSeek(time,session:request.session.receiver)
                    close()
                }).id(request.id)
            }
        }
        .task(id:retry) { await load() }
        .task(id:pending) { [pending] in
            if let pending { await respond(pending) }
        }
        .onChange(of:current,initial:true) { if !current { close() } }
        .onChange(of:phase) { _,next in
            if next != .active { confirmingDisable = false }
            if next != .active,!visit.script.httpDomains.isEmpty { close(); return }
            if next == .background,BpxMenuNotes.edition(visit.script) == .bundled { close() }
        }
        .onDisappear { if !closed { clearPanel() } }
    }
}
