// GPL-3.0 · VideoPlayerMenuEntries, DanmakuPoolSheet, VideoPlayerOverlay.
// AVKit keeps control of the system video layer. A standard sheet on the
// fullscreen controller reuses the detail player's existing SwiftUI tools.
import SwiftUI
import AVKit
import AVFAudio

struct NativePlaybackPanel:View {
    enum Destination {
        case menu(FullscreenTool)
        case playerExtension(BpxPlayerActions.Panel)
        case bullet(BulletSelection)
        case button(BasNavigation.Request,FullscreenBulletPool.Page)
        case compose(DanmakuComposerPolicy.Visit)
        case login
    }
    let engine:Transport
    let visit:FullscreenMenu.Visit
    let video:Media
    let destination:Destination
    let active:() -> Bool
    let activeWindow:() -> String?
    let restored:DanmakuComposerPolicy.Draft?
    let draft:(DanmakuComposerPolicy.Saved?) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(VideoNoteEntry.key) private var showVideoNotes = true
    @State private var login = false
    @State private var editorPause = DanmakuComposerPolicy.NativePause()
    @State private var editorFinished = false
    @AppStorage("dmAdvanced") private var advanced = true
    @AppStorage("dmTap") private var taps = true
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("dmHotBar") private var hot = true

    private var outputs:[String] {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        guard ports.allSatisfy({ !$0.uid.isEmpty && $0.portType != .airPlay }) else { return [] }
        return ports.map { $0.portType.rawValue + "|" + $0.uid }.sorted()
    }
    private func playback(_ composer:DanmakuComposerPolicy.Visit) -> PlaybackLifetimePolicy.Identity? {
        guard active(),phase == .active,let window = activeWindow(),!privateMode,
              !UserDefaults.standard.bool(forKey:"privateMode"),library.sleepFinished == nil,
              engine.nativeToolVisit == visit,engine.nativeToolOwner === library,
              !engine.offline,!engine.captionSeekPending,engine.dragPreview == nil,!engine.heldRate.pressing,
              engine.player.currentItem?.status == .readyToPlay,
              let user = library.account?.id,composer.source.scope == library.historyScope,
              composer.source.key == visit.key,composer.source.aid == visit.aid,composer.source.cid == video.cid,
              engine.postingTarget(for:video,user:user) == composer.source || engine.bulletSendingRestriction != nil
        else { return nil }
        return .init(media:visit.key,scope:visit.scope,player:composer.source.session,pair:visit.pair,
                     detail:visit.seat,route:engine.outputRevision,window:window,seek:engine.seekRevision,
                     deadline:engine.countdown,afterCurrent:engine.afterCurrent)
    }
    private func beginEditing() {
        guard case .compose(let composer) = destination,valid else { return }
        let player = engine.player
        let moving = player.timeControlStatus == .playing && player.rate > 0
        guard editorPause.begin(composer,identity:playback(composer),outputs:outputs,playing:moving,
                                requested:engine.tapPlaybackIntent,position:player.currentTime().seconds,
                                duration:engine.duration) else { return }
        // Transport pauses both tracks and updates its shared presentation
        // clock. Capture the command after pause() has invalidated older ones.
        engine.pause()
        editorPause.paused(engine.currentInlineCommand)
    }
    private func endEditing() {
        guard case .compose(let composer) = destination else { return }
        editorFinished = true
        let player = engine.player
        let stopped = !engine.playing && !engine.buffering && !engine.toggleWillPause &&
            player.timeControlStatus == .paused && player.rate == 0 && !AVAudioSession.sharedInstance().isOtherAudioPlaying
        if editorPause.finish(composer,identity:playback(composer),command:engine.currentInlineCommand,outputs:outputs,
                              position:player.currentTime().seconds,duration:engine.duration,stopped:stopped) {
            engine.play()
        }
    }

    private var valid:Bool {
        guard active(),engine.nativeToolVisit == visit,engine.nativeToolOwner === library,
              video.key == visit.key,video.aid == visit.aid else { return false }
        switch destination {
        case .button(let request,let page):
            return taps && advanced && danmaku && !privateMode && !engine.offline &&
                !page.source.offline && page == engine.poolPage && engine.story == nil &&
                video.interactive != true && request.origin.media == visit.key &&
                request.origin.scope == library.historyScope && request.origin.revision == page.revision &&
                request.origin.seek == engine.seekRevision
        case .bullet(let selection):
            return danmaku && (selection.hot == nil ? taps : hot) &&
                selection.native == visit && engine.recognizesBullet(selection)
        case .playerExtension(let panel):return !privateMode && panel.current(engine,library)
        case .menu(let tool):
            switch tool.action {
            case .notes:return !engine.offline &&
                VideoNoteEntry.available(aid:visit.aid,enabled:showVideoNotes,privateMode:privateMode)
            case .timer,.danmakuSettings:return true
            case .clip:return !privateMode && tool.current(engine,library)
            default:return tool.current(engine,library)
            }
        case .compose(let composer):
            guard !privateMode,let user = library.account?.id else { return false }
            return composer.source == engine.postingTarget(for:video,user:user)
        case .login:return library.account == nil && !privateMode
        }
    }
    private func notes() -> some View {
        let part = VideoSummaryPolicy.Part(video.cid,in:engine.parts.map(\.id))
        let stamp = Int(exactly:engine.surfaceClock.rounded(.down)) ?? 0
        return VideoNoteSheet(item:video,time:max(0,stamp),summaryPart:part,frameValid:{ valid },timestampProvider:{
            guard valid,phase == .active,let seconds = Int(exactly:engine.surfaceClock.rounded(.down)),seconds >= 0 else {
                return nil
            }
            return VideoNoteStamp(seconds:seconds,cid:video.cid,index:part.index,cidCount:part.count,
                                  label:VideoNote.stamp(seconds))
        })
    }
    @ViewBuilder private func menu(_ tool:FullscreenTool) -> some View {
        switch tool.action {
        case .pool:
            FullscreenPoolView(tool:tool,engine:engine) {
                guard valid,phase == .active,!privateMode,library.account == nil,!engine.offline else { return }
                login = true
            }
            .sheet(isPresented:$login) { LoginPage() }
        case .info:PlaybackInformationPanel(engine:engine)
        case .clip:
            if let clip = tool.clip { PlayerClipStudio(engine:engine,session:clip,title:video.title) }
        case .notes:notes()
        case .cover:FullscreenCover(tool:tool,engine:engine)
        case .download:CachePicker(item:video,parts:engine.parts)
        case .timer,.danmakuSettings:
            NavigationStack {
                Group {
                    if tool.action == .timer {
                        List { TimerAction(engine:engine) }
                            .navigationTitle("定时关闭")
                    } else {
                        BulletPreferences(engine:engine)
                    }
                }.toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
                }
            }.overlay {
                if tool.action == .timer { SleepFinishedPrompt() }
            }
        default:EmptyView()
        }
    }
    var body:some View {
        PrivacyGate {
            if valid {
                switch destination {
                case .login:LoginPage()
                case .menu(let tool):menu(tool)
                case .playerExtension(let panel):panel.content(engine).id(panel.id)
                case .bullet(let selection):
                    BulletMenu(selection:selection,engine:engine)
                case .button(let request,_):
                    NativeDanmakuLink(engine:engine,request:request,current:{ valid })
                case .compose(let composer):
                    SendBullet(item:video,engine:engine,visit:composer,nativeVisit:visit,restored:restored,
                        changed:{ value in
                            if !editorFinished,valid { draft(.init(source:composer.source,draft:value)) }
                        },finish:{ sent in
                            guard !editorFinished,active() else { return }
                            editorFinished = true
                            if sent { draft(nil) }
                            dismiss()
                        })
                }
            } else {
                Color.clear
            }
        }
        .onAppear { beginEditing() }
        .onDisappear {
            endEditing()
            if case .bullet(let selection) = destination {
                engine.clearPoolFocus(selection)
                selection.releaseCapture()
            }
        }
        .onChange(of:phase) { _,next in
            if next != .active,case .compose = destination { editorPause.discard() }
            if next == .background,case .bullet(let selection) = destination {
                engine.clearPoolFocus(selection)
                selection.releaseCapture()
                dismiss()
            }
        }
        .onChange(of:valid,initial:true) { _,current in if !current { dismiss() } }
    }
}

// Use the same typed destination and service lookup as the inline BAS host.
// AVKit keeps the detail page covered, so open a verified target in place.
private struct NativeDanmakuLink:View {
    let engine:Transport
    let request:BasNavigation.Request
    let current:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var lookup:UUID?
    @State private var failure:String?
    @State private var web:BasNavigation.WebVisit?
    @State private var closed = false
    private var allowed:Bool {
        !closed && phase == .active && current() && engine.nativeToolOwner === library &&
            !UserDefaults.standard.bool(forKey:"privateMode")
    }
    var body:some View {
        NavigationStack {
            List {
                Text(verbatim:request.target.prompt)
                if let failure { Text(failure).foregroundStyle(.secondary) }
                if lookup != nil { ProgressView("正在确认播放内容") }
                Button("在当前播放器播放") {
                    guard allowed,lookup == nil,web == nil else { return }
                    failure = nil
                    lookup = UUID()
                }
                Button("打开哔哩哔哩网页版") {
                    guard allowed,lookup == nil,web == nil,let url = request.target.webAddress else { return }
                    engine.pause()
                    web = .init(id:request.id,url:url,origin:request.origin)
                }
            }
            .disabled(!allowed || lookup != nil || web != nil)
            .navigationTitle("打开弹幕指向的站内视频？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { cancel() } }
        }
        .presentationDetents([.medium,.large])
        .sheet(item:$web,onDismiss:{ cancel() }) { site in
            PrivacyGate {
                if current(),site.accepts(scope:library.historyScope,media:engine.source?.key,locked:library.privacy.locked) {
                    WebPage(url:site.url).ignoresSafeArea()
                }
            }
        }
        .task(id:lookup) { [key = lookup] in
            guard let key,lookup == key else { return }
            defer { if key == lookup { lookup = nil } }
            guard allowed,!Task.isCancelled else { return }
            do {
                let item = try await Service.shared.basMedia(request)
                guard !Task.isCancelled,key == lookup,allowed else { return }
                guard let item else {
                    failure = "无法核实视频、分集或时间，已保留当前播放"
                    return
                }
                closed = true
                dismiss()
                engine.start(item,library:library,jump:request.target.seconds,part:item.cid,continuing:true,forcedPlay:true)
            } catch {
                guard !Task.isCancelled,key == lookup,allowed,!(error is CancellationError) else { return }
                failure = "无法载入站内视频，已保留当前播放"
            }
        }
        .onChange(of:phase) { _,next in
            if next == .background { cancel() }
            else if next != .active { lookup = nil }
        }
        .onDisappear { lookup = nil }
    }
    private func cancel() {
        guard !closed else { return }
        closed = true
        lookup = nil
        web = nil
        dismiss()
    }
}
