// GPL-3.0 · PortraitPlayerChrome, PortraitVideoPager, PortraitDetailSheet.
// The outer pager owns taps, lock/zoom feedback, the bottom timeline and navigation.
import SwiftUI
import AVKit
import AVFAudio

// Match the presenting pager's scene. Other foreground scenes must never
// grant permission to resume playback on this page.
private struct PortraitComposerWindow:UIViewRepresentable {
    @MainActor final class Reference {
        weak var view:UIView?
        var active:String? {
            guard let scene = view?.window?.windowScene,scene.activationState == .foregroundActive else { return nil }
            return scene.session.persistentIdentifier
        }
    }
    let reference:Reference
    func makeUIView(context:Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        reference.view = view
        return view
    }
    func updateUIView(_ view:UIView,context:Context) { reference.view = view }
}

private struct PortraitChromeTitle:View {
    let title:String
    @State private var expanded = false
    @State private var twoLines:CGFloat = 0
    @State private var natural:CGFloat = 0
    private var overflows:Bool { twoLines > 0 && natural > twoLines + 0.5 }
    private func text(_ lines:Int) -> some View {
        Text(verbatim:title).font(.subheadline).lineSpacing(2).multilineTextAlignment(.leading)
            .lineLimit(lines).fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        Group {
            if expanded || overflows {
                Button { expanded.toggle() } label: {
                    text(expanded ? 6 : 2).padding(.vertical,4).contentShape(Rectangle())
                }
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityHint(expanded ? "收起标题" : "展开标题")
            } else { text(2).padding(.vertical,4) }
        }
        .background {
            // Compare the same title at the final available width. The extra
            // line detects truncation without measuring an unbounded overlay.
            ZStack {
                text(2).onGeometryChange(for:CGFloat.self) { $0.size.height } action:{ twoLines = $0 }
                text(3).onGeometryChange(for:CGFloat.self) { $0.size.height } action:{ natural = $0 }
            }.hidden().accessibilityHidden(true).allowsHitTesting(false)
        }
    }
}

struct PortraitShortMenuActions {
    var clean,lock,style,previous,next,reject,landscape:(() -> Void)?
    var horizontal = false
    var heat = false
    var rejected = false
}

struct ShortMenuHistory:View {
    let value:ShortMenuPolicy
    let restore:(String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(value.dislikedBvids.reversed()),id:\.self) { bv in
                        let recent = value.recentDislikedVideos.last { $0.bvid == bv }
                        HStack(spacing:12) {
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim:recent?.title.trimmed.or(bv) ?? bv).lineLimit(2)
                                if let recent,!recent.creatorName.isEmpty {
                                    Text(verbatim:recent.creatorName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("恢复") { restore(bv) }
                                .buttonStyle(.bordered)
                                .accessibilityLabel(Text("恢复推荐 " + (recent?.title.trimmed.or(bv) ?? bv)))
                        }
                    }
                } footer: {
                    Text("只影响当前账号在本机收到的后续竖屏推荐。恢复后可再次推荐该视频，当前列表顺序保持不变。")
                }
            }
            .overlay { if value.dislikedBvids.isEmpty { ContentUnavailableView("暂无隐藏视频",systemImage:"eye") } }
            .navigationTitle("竖屏不感兴趣")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct PortraitChrome<ProgressEntries:View>:View {
    let engine:Transport
    let item:Media
    @Binding var visible:Bool
    @Binding var modalID:UUID?
    @Binding var portraitComposer:DanmakuComposerPolicy.PortraitSession<PortraitPageOwner>
    private var modal:Bool { modalID != nil }
    let enabled:Bool
    let supplement:() -> PortraitPageOwner?
    let presentedPage:() -> PortraitPageOwner?
    let openChapters:(PortraitPageOwner,[Chapter]) -> Void
    let menuActions:PortraitShortMenuActions
    let episodeLabel:String?
    let playbackValue:String
    let toggle:() -> Void
    let episodes:() -> Void
    let introduction:() -> Void
    let details:() -> Void
    let enhance:() -> Void
    let previewAuthor:() -> Void
    let follow:AnyView
    let dislike:AnyView
    let engagementSettings:AnyView
    let progressEntries:ProgressEntries

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage("danmaku") private var bullets = true
    @AppStorage("chapterPosition") private var chapterPosition = 1
    @AppStorage("rateOptions") private var rates = ""
    @State private var openPanel:Panel?
    @State private var presentation:Panel?
    @State private var editorPause = DanmakuComposerPolicy.NativePause()
    @State private var editorWindow = PortraitComposerWindow.Reference()
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(PortraitMenu.key) private var menuPreference = ""
    @State private var reload:UInt = 0
    @State private var reloadCaptions:UUID?
    @State private var warning:String?

    private enum Tool:Equatable { case captions,send,nearby,editor,settings,summary,frame }
    private struct Panel:Identifiable {
        let id = UUID()
        let tool:Tool
        let media:Media
        let captions:UUID
        let scope:HistoryScope
        let loan:UUID?
        let composer:DanmakuComposerPolicy.Visit?
        let page:PortraitPageOwner?
        let initial:DanmakuComposerPolicy.Draft?
        let available:Set<PortraitMenu.Item>
        var capture:PlayerFramePreview? = nil
        var summary:VideoSummaryPolicy.Visit? = nil
    }
    private struct Load:Equatable {
        let owner:PortraitPageOwner
        let voice:UUID
        let reload:UInt
    }
    private var source:Media? {
        guard engine.portraitPager,library.activeVideo === engine,
              let current = engine.source,current.kind == .video,current.bv == item.bv,
              item.cid == 0 || item.cid == current.cid,
              item.aid <= 0 || current.aid <= 0 || item.aid == current.aid else { return nil }
        return current
    }
    private var accessible:Bool {
        enabled && phase == .active && !modal && !library.privacy.locked && !library.showLogin &&
        !engine.inPictureInPicture && !engine.requestingPicture && !engine.controlsLocked &&
        !engine.storySwitching && engine.storyPrompt == nil
    }
    private var interactive:Bool {
        accessible && visible && source != nil && engine.ready && !engine.busy && engine.error == nil
    }
    private var captionPage:PortraitPageOwner? {
        guard let source,let page = supplement(),page.slot == item.key,page.key == source.key,
              page.scope == library.historyScope,page.loan == engine.portraitLoan?.id,
              PortraitProgressPolicy.Captions.belongs(bv:page.bv,cid:page.cid,session:page.captions,
                  sourceBV:source.bv,sourceCID:source.cid,currentSession:engine.subtitles.identity)
        else { return nil }
        return page
    }
    private var captionLoad:Load? {
        // PortraitPageSupplement loads one player-info response for captions
        // and chapters. A shared, initialized empty directory is reusable too.
        guard !engine.offline,engine.ready,let owner = captionPage,
              !engine.subtitles.initialized || engine.subtitles.awaitingVoiceDirectory ||
                (reloadCaptions == owner.captions && engine.subtitles.lacksDirectory)
        else { return nil }
        return Load(owner:owner,voice:engine.subtitles.voiceRevision,reload:reload)
    }
    private func load(_ request:Load?) async {
        guard !Task.isCancelled,let request,let current = source,request == captionLoad else { return }
        let captions = engine.subtitles
        let token = captions.startDirectoryLoad()
        defer {
            captions.endDirectoryLoad(token)
            if request.reload == reload,request.voice == captions.voiceRevision,
               reloadCaptions == request.owner.captions { reloadCaptions = nil }
        }
        do {
            let info = try await engine.playerInfo(for:current)
            guard captions.ownsDirectory(token),request == captionLoad else { return }
            engine.setPlayerDetails(info,for:request.owner.key)
        } catch is CancellationError { return }
        catch {
            guard captions.ownsDirectory(token),request == captionLoad else { return }
            engine.missingPlayerDetails(for:request.owner.key)
        }
    }
    private func owns(_ panel:Panel) -> Bool {
        guard modalID == panel.id,presentation?.id == panel.id,!library.privacy.locked,panel.scope == library.historyScope,
              panel.loan == engine.portraitLoan?.id,panel.media.key == source?.key,panel.captions == engine.subtitles.identity,
              !engine.inPictureInPicture,!engine.requestingPicture else { return false }
        if panel.tool == .captions || panel.tool == .editor || panel.tool == .settings ||
           panel.tool == .summary || panel.tool == .frame {
            guard let page = panel.page,page.slot == item.key,page == presentedPage() else { return false }
            if panel.tool == .summary {
                guard !privateMode,!engine.offline,engine.detailConfirmed,let summary = panel.summary,
                      summary.owns(source,seat:panel.id,scope:library.historyScope,loggedIn:library.account?.id)
                else { return false }
            }
            if panel.tool == .frame {
                guard let capture = panel.capture,capture.matches(engine,library:library) else { return false }
            }
        } else if panel.tool == .nearby {
            guard !privateMode,!library.showLogin,!engine.dlna.active,!engine.usingProjection else { return false }
        }
        return true
    }
    private var composerPage:PortraitPageOwner? {
        guard !privateMode,!UserDefaults.standard.bool(forKey:"privateMode"),!library.showLogin,
              !engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.dlna.busy,!engine.usingProjection,!engine.offline,engine.ready,
              let source,let page = supplement(),page.slot == item.key,page.key == source.key,
              page.aid == source.aid,page.cid == source.cid,page.bv == source.bv,
              page.loan == engine.portraitLoan?.id,page.scope == library.historyScope,
              page.scope.primary > 0,page.scope.primary == library.account?.id,
              let current = engine.player.currentItem,page.item == ObjectIdentifier(current),
              page.pair != nil,page.pair == engine.logPair else { return nil }
        return page
    }
    private func ownsEditor(_ panel:Panel) -> Bool {
        guard openPanel?.id == panel.id,owns(panel),let visit = panel.composer,
              let page = composerPage,page == panel.page else { return false }
        return portraitComposer.owns(visit,page:page)
    }
    private var outputs:[String] {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        guard ports.allSatisfy({ !$0.uid.isEmpty && $0.portType != .airPlay }) else { return [] }
        return ports.map { $0.portType.rawValue + "|" + $0.uid }.sorted()
    }
    private func playback(_ panel:Panel) -> PlaybackLifetimePolicy.Identity? {
        guard owns(panel),phase == .active,let window = editorWindow.active,library.sleepFinished == nil,
              let editor = panel.composer,let page = composerPage,page == panel.page,let pair = page.pair,
              !engine.captionSeekPending,engine.dragPreview == nil,!engine.heldRate.pressing,
              engine.player.currentItem?.status == .readyToPlay else { return nil }
        return .init(media:page.key,scope:page.scope,player:editor.source.session,pair:pair,
                     detail:panel.id,route:engine.outputRevision,window:window,seek:engine.seekRevision,
                     deadline:engine.countdown,afterCurrent:engine.afterCurrent)
    }
    private func beginEditing(_ panel:Panel) {
        guard let editor = panel.composer else { return }
        editorPause = .init()
        let player = engine.player
        let moving = player.timeControlStatus == .playing && player.rate > 0
        if editorPause.begin(editor,identity:playback(panel),outputs:outputs,playing:moving,
                             requested:engine.tapPlaybackIntent,position:player.currentTime().seconds,
                             duration:engine.duration,portrait:true) {
            engine.pause()
            editorPause.paused(engine.currentInlineCommand)
        }
    }
    private func open(_ tool:Tool,from expected:PortraitPageOwner? = nil,capture:PlayerFramePreview? = nil) {
        guard interactive,openPanel == nil,presentation == nil,let media = source else { return }
        var composer:DanmakuComposerPolicy.Visit?
        var owner:PortraitPageOwner?
        var initial:DanmakuComposerPolicy.Draft?
        if tool == .captions || tool == .editor || tool == .settings || tool == .summary || tool == .frame {
            guard let expected,expected == captionPage,expected == presentedPage() else { return }
            owner = expected
        } else if tool == .nearby {
            guard !privateMode,PlayerNearbyUI.available(engine,key:media.key,library:library) else { return }
        } else {
            guard !privateMode,!engine.offline,media.episodeHidesBullets != true,media.aid > 0,media.cid > 0 else { return }
            guard let user = library.account?.id else { library.showLogin = true; return }
            guard let page = composerPage,let target = engine.postingTarget(for:media,user:user),
                  target.scope?.accepts(library.historyScope,loggedIn:user) == true else {
                warning = engine.bulletSendingRestriction ?? "当前分 P 暂时无法发送弹幕"
                return
            }
            let editor = DanmakuComposerPolicy.Visit(source:target,portrait:true)
            guard let draft = portraitComposer.open(editor,bv:media.bv,page:page) else { return }
            composer = editor
            initial = draft
            owner = page
        }
        var value = Panel(tool:tool,media:media,captions:engine.subtitles.identity,
                          scope:library.historyScope,loan:engine.portraitLoan?.id,composer:composer,
                          page:owner,initial:initial,available:tool == .editor ? availableMenu : [])
        if tool == .summary {
            guard !privateMode,!engine.offline,engine.detailConfirmed,
                  let visit = VideoSummaryPolicy.Visit(media,scope:value.scope,seat:value.id) else { return }
            value.summary = visit
        } else if tool == .frame {
            guard let capture,capture.matches(engine,library:library) else { return }
            value.capture = capture
        }
        cancelFrame()
        presentation = value
        modalID = value.id
        openPanel = value
        beginEditing(value)
    }
    private func invalidatePanel() {
        cancelFrame()
        openPanel = nil
        warning = nil
        editorPause.discard()
        if let editor = presentation?.composer { portraitComposer.cancel(editor) }
    }
    private func endSheet(resume:Bool) {
        guard let panel = presentation else { return }
        defer {
            if modalID == panel.id { modalID = nil }
            presentation = nil
            editorPause.discard()
        }
        guard let editor = panel.composer else { return }
        portraitComposer.cancel(editor)
        guard resume,owns(panel) else { return }
        let player = engine.player
        let stopped = !engine.playing && !engine.buffering && !engine.toggleWillPause &&
            player.timeControlStatus == .paused && player.rate == 0 && !AVAudioSession.sharedInstance().isOtherAudioPlaying
        if editorPause.finish(editor,identity:playback(panel),command:engine.currentInlineCommand,outputs:outputs,
                              position:player.currentTime().seconds,duration:engine.duration,stopped:stopped) {
            engine.play()
        }
    }
    @ViewBuilder private func sheet(_ panel:Panel) -> some View {
        PrivacyGate {
            if owns(panel) {
                switch panel.tool {
                case .summary:
                    if let visit = panel.summary {
                        VideoSummary(visit:visit,engine:engine,portraitOwner:{
                            openPanel?.id == panel.id && owns(panel) ? panel.id : nil
                        }).id(panel.id)
                    }
                case .frame:
                    if let capture = panel.capture {
                        PlayerFrameSheet(capture:capture,valid:{
                            openPanel?.id == panel.id && owns(panel)
                        },commit:{ note in
                            guard openPanel?.id == panel.id,owns(panel),phase == .active,
                                  !note.trimmed.isEmpty else { return }
                            library.addNote(note,to:capture.item,at:capture.second)
                            openPanel = nil
                            engine.showFeedback(.message("已保存到本机笔记","checkmark.circle"))
                        }).id(capture.id)
                    }
                case .editor:
                    PortraitMenuEditor(available:panel.available).id(panel.id)
                case .settings:
                    NavigationStack {
                        PlaybackGestures()
                            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { openPanel = nil } } }
                    }
                case .nearby:
                    NearbyPanel().environment(library).id(panel.id)
                case .captions:
                    CaptionPanel(engine:engine,item:panel.media) {
                        if owns(panel),panel.page == captionPage {
                            reloadCaptions = panel.captions
                            reload &+= 1
                        }
                    }
                    .id(panel.id)
                    .disabled(phase != .active || engine.storySwitching || engine.controlsLocked)
                case .send:
                    if let visit = panel.composer,ownsEditor(panel) {
                        SendBullet(item:panel.media,engine:engine,visit:visit,
                            restored:panel.initial,ownsEditor:{ ownsEditor(panel) },changed:{ draft in
                                guard ownsEditor(panel) else { return }
                                portraitComposer.change(draft,for:visit,page:composerPage)
                            },finish:{ delivered in
                                guard ownsEditor(panel) else { return }
                                if delivered {
                                    guard portraitComposer.delivered(visit,page:composerPage) else { return }
                                    engine.showFeedback(.message("发送成功","checkmark.circle"))
                                }
                                openPanel = nil
                            }).id(visit.id)
                    }
                }
            } else {
                Button("返回播放") { openPanel = nil }
            }
        }
    }

    private var profile:Media { source ?? item }
    private var name:String { profile.name.trimmed.or(item.name.trimmed) }
    private var face:String { profile.avatar.trimmed.or(item.avatar.trimmed) }
    private var heading:String { item.title.trimmed.or(profile.title.trimmed) }
    @AppStorage("showOnlineCount") private var showAudience = false
    private var audience:WatchingSession.Visit? {
        guard let source else { return nil }
        return engine.audienceVisit(source,active:showAudience && accessible && visible && !engine.inFullScreen)
    }
    private var authorLine:some View {
        HStack(spacing:8) {
            Cover(face,symbol:"person.fill").frame(width:32,height:32).clipShape(Circle())
            Text(verbatim:name).font(.subheadline.bold()).lineLimit(1)
        }.frame(minHeight:44).contentShape(Rectangle())
    }
    @ViewBuilder private var metadata:some View {
        HStack(spacing:8) {
            if !name.isEmpty {
                if profile.mid > 0,engine.detailConfirmed,!engine.offline {
                    Button { if accessible { previewAuthor() } } label: { authorLine }
                        .accessibilityLabel("预览 UP 主 " + name)
                        .accessibilityIdentifier("portrait-author")
                } else if let author = Media.author(profile.mid > 0 ? profile.mid : item.mid,name,face) {
                    NavigationLink(value:author) { authorLine }
                        .accessibilityLabel("查看 UP 主 " + name)
                } else { authorLine }
                follow
            }
            Spacer(minLength:0)
            Button {
                guard accessible else { return }
                details()
            } label: {
                Label("详情和评论",systemImage:"text.bubble").font(.subheadline.weight(.medium))
                    .lineLimit(1).minimumScaleFactor(0.8).frame(minHeight:44)
            }
            .layoutPriority(1)
            .accessibilityIdentifier("portrait-details")
            more
        }
        .modifier(WatchingVisibility(engine:engine,request:audience))
        if !menuActions.horizontal,let text = engine.audienceText(audience) {
            Label(text,systemImage:"person.2").font(.caption.monospacedDigit())
                .lineLimit(1).foregroundStyle(.white.opacity(0.9))
                .accessibilityIdentifier("portrait-online-count")
        }
        if !menuActions.horizontal,!heading.isEmpty {
            PortraitChromeTitle(title:heading).id(item.key + "|" + heading)
        }
        if !menuActions.horizontal,let episodeLabel,!episodeLabel.isEmpty {
            Button {
                guard interactive else { return }
                episodes()
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"rectangle.stack")
                    Text(verbatim:episodeLabel).lineLimit(1)
                    Spacer(minLength:4)
                    Image(systemName:"chevron.right").font(.caption)
                }
                .font(.subheadline.weight(.medium)).padding(.horizontal,10)
                .frame(minHeight:44).background(.black.opacity(0.26),in:.rect(cornerRadius:10))
                .contentShape(Rectangle())
            }
            .disabled(!interactive).accessibilityIdentifier("portrait-episodes")
        }
    }

    private func clock(_ seconds:Double) -> String {
        guard seconds.isFinite,seconds >= 0,seconds < 1e10 else { return "--:--" }
        return Format.clock(Int(seconds))
    }
    private var playback:some View {
        // While the URL is pending the button controls playWhenReady.
        // Keep its icon and VoiceOver label in sync with the actual action.
        let moving = source != nil && engine.toggleWillPause
        let shown = source?.key
        let scope = library.historyScope
        let elapsed = source == nil ? "--:--" : clock(engine.clock)
        let total = source == nil || engine.duration <= 0 ? "--:--" : clock(engine.duration)
        return HStack(spacing:0) {
            Button {
                guard accessible,scope == library.historyScope,shown == source?.key,
                      moving == (source != nil && engine.toggleWillPause) else { return }
                toggle()
            } label: {
                Image(systemName:moving ? "pause.fill" : "play.fill")
                    .font(.title3).frame(width:44,height:48).contentShape(Rectangle())
            }
            .accessibilityIdentifier("story-play")
            .accessibilityLabel(moving ? "暂停" : "播放")
            .accessibilityValue(Text(verbatim:playbackValue))
            ViewThatFits(in:.horizontal) {
                Text(verbatim:elapsed + " / " + total).fixedSize()
                Text(verbatim:elapsed).fixedSize()
            }
            .lineLimit(1).font(.caption.monospacedDigit().weight(.medium))
            .accessibilityLabel(Text(verbatim:elapsed + " / " + total))
        }
    }
    private func icon(_ symbol:String,name:String,active:Bool = false,
                      action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:19,weight:.medium))
                .foregroundStyle(active ? Color.accentColor : Color.white)
                .frame(width:44,height:48).contentShape(Rectangle())
        }.accessibilityLabel(Text(name))
    }
    private var speed:some View {
        let key = source?.key
        let session = engine.subtitles.identity
        let current = String(format:"%g×",engine.rate)
        return Menu {
            ForEach(RateChoices.display(RateChoices.options(rates),current:engine.rate),id:\.self) { rate in
                Button {
                    guard key != nil,key == source?.key,session == engine.subtitles.identity,
                          interactive,!engine.live else { return }
                    engine.speed(rate)
                } label: {
                    let label = String(format:"%g×",rate)
                    if engine.rate == rate { Label(label,systemImage:"checkmark") }
                    else { Text(label) }
                }.disabled(engine.rate == rate)
            }
        } label: {
            Text(current).monospacedDigit().fontWeight(.semibold).frame(minWidth:48,minHeight:48)
        }
        .accessibilityLabel("播放倍速").accessibilityValue(Text(current))
    }
    private var selectableQuality:Bool {
        !engine.qualityMenu.isEmpty && !engine.dlna.busy && !engine.dlna.active
    }
    @ViewBuilder private var quality:some View {
        if selectableQuality {
            let key = source?.key
            let session = engine.subtitles.identity
            let current = engine.qualityControlTitle
            let pair = engine.logPair
            Menu {
                if let pending = engine.pendingTier {
                    Button {
                        guard interactive,key == source?.key,session == engine.subtitles.identity else { return }
                        engine.stopFetchingTier(pending.id)
                    } label: { Label("取消获取画质",systemImage:"xmark.circle") }
                }
                ForEach(engine.qualityMenu) { row in
                    Button {
                        guard interactive,key != nil,key == source?.key,session == engine.subtitles.identity,
                              selectableQuality else { return }
                        engine.selectQuality(row,pair:pair)
                    } label: {
                        if engine.qualitySelected(row) { Label(engine.qualityActionTitle(row),systemImage:"checkmark") }
                        else { Text(engine.qualityActionTitle(row)) }
                    }.disabled(!row.selectable)
                }
            } label: {
                Text(current).fontWeight(.medium).lineLimit(1)
                    .padding(.horizontal,6).frame(minWidth:48,minHeight:48)
            }.accessibilityLabel("选择清晰度").accessibilityValue(Text(current))
        }
    }
    // VideoPlayerOverlay.PortraitMoreMenuEntry.SUBTITLES. Keep the main
    // caption sheet available for imports and empty directories. The quick
    // menu lists only the current page's bound tracks, even before cues load.
    @ViewBuilder private func captionChoices(_ page:PortraitPageOwner) -> some View {
        let session = engine.subtitles
        let tracks = PortraitProgressPolicy.Captions.options(session.tracks)
        let mode = session.mode
        let status = mode == .primary ? (session.primary?.label ?? mode.label) : mode.label
        if !tracks.isEmpty,session.primary != nil || session.secondary != nil {
            Menu {
                Button {
                    guard interactive,page == captionPage else { return }
                    session.display(.off)
                } label: {
                    if mode == .off { Label("关闭字幕",systemImage:"checkmark") }
                    else { Text("关闭字幕") }
                }
                ForEach(tracks) { track in
                    Button {
                        guard interactive,page == captionPage,
                              let chosen = PortraitProgressPolicy.Captions.selection(track,in:session.tracks)
                        else { return }
                        // swap normally preserves bilingual playback. The
                        // quick track action selects only the chosen language.
                        if chosen == session.primary { session.display(.primary) }
                        else {
                            if session.mode.second { session.display(.off) }
                            session.swap(chosen,first:true)
                        }
                    } label: {
                        if mode == .primary,track == session.primary {
                            Label { Text(verbatim:track.label) } icon: { Image(systemName:"checkmark") }
                        } else { Text(verbatim:track.label) }
                    }
                }
                if session.supports(.bilingual) {
                    Button {
                        guard interactive,page == captionPage,session.supports(.bilingual) else { return }
                        session.display(.bilingual)
                    } label: {
                        if mode == .bilingual { Label("双语字幕",systemImage:"checkmark") }
                        else { Text("双语字幕") }
                    }
                }
                Divider()
                Button("字幕设置与导入",systemImage:"slider.horizontal.3") { open(.captions,from:page) }
            } label: {
                Label("字幕 · \(status)",systemImage:mode == .off ? "captions.bubble" : "captions.bubble.fill")
            }
            .disabled(!interactive)
            .accessibilityIdentifier("portrait-more-subtitles")
        }
    }
    @State private var frameTicket:UUID?
    @State private var captureTask:Task<Void,Never>?
    private func cancelFrame() {
        frameTicket = nil
        captureTask?.cancel()
        captureTask = nil
    }
    // Screen capture belongs to the displayed AVPlayerItem, independently
    // of the lazy cell's lifetime. No second player, seek or resume action.
    private func captureFrame(_ page:PortraitPageOwner) {
        guard frameTicket == nil,validMenu(.screenshot,page),let media = source,
              let output = engine.player.currentItem,ObjectIdentifier(output) == page.item else { return }
        let ticket = UUID()
        let seek = engine.seekRevision
        let route = engine.outputRevision
        frameTicket = ticket
        captureTask = Task { @MainActor [weak output] in
            defer { if frameTicket == ticket { frameTicket = nil; captureTask = nil } }
            guard let output else { return }
            func current() -> Bool {
                !Task.isCancelled && frameTicket == ticket && page == captionPage && interactive &&
                seek == engine.seekRevision && route == engine.outputRevision &&
                output === engine.player.currentItem &&
                PlayerFramePreview.available(engine,library:library)
            }
            guard current(),let position = ShortMenuPolicy.milliseconds(output.currentTime().seconds) else { return }
            do {
                let image = try await engine.currentFrame()
                guard current() else { return }
                let preview = PlayerFramePreview(image:image,item:media,scope:page.scope,positionMS:position,
                                               engine:engine,output:output)
                frameTicket = nil
                captureTask = nil
                open(.frame,from:page,capture:preview)
            } catch is CancellationError {
            } catch {
                if current() { warning = "当前画面无法截取" }
            }
        }
    }
    private var availableMenu:Set<PortraitMenu.Item> {
        guard let media = source,captionPage != nil else { return [] }
        var slots:Set<PortraitMenu.Item> = [.settings,.details,.subtitles]
        if menuActions.lock != nil { slots.insert(.lock) }
        if menuActions.landscape != nil { slots.insert(.landscape) }
        if menuActions.clean != nil { slots.insert(.clean) }
        if menuActions.style != nil { slots.insert(.style) }
        if menuActions.reject != nil,!privateMode { slots.insert(.notInterested) }
        if menuActions.previous != nil { slots.insert(.previous) }
        if menuActions.next != nil { slots.insert(.next) }
        if episodeLabel?.isEmpty == false { slots.insert(.episodes) }
        if menuActions.heat { slots.insert(.heatmap) }
        if !engine.chapters.isEmpty { slots.insert(.chapters) }
        if !engine.offline,engine.detailConfirmed,media.episode == 0,media.aid > 0,media.cid > 0 {
            slots.insert(.dislike)
            if !privateMode { slots.insert(.summary) }
        }
        if PlayerFramePreview.available(engine,library:library) { slots.insert(.screenshot) }
        if media.episodeHidesBullets != true {
            slots.insert(.danmaku)
            if !privateMode,!engine.offline,media.aid > 0,media.cid > 0 { slots.insert(.send) }
        }
        if engine.voiceOptions != nil { slots.insert(.translation) }
        return slots
    }
    private func validMenu(_ slot:PortraitMenu.Item,_ page:PortraitPageOwner) -> Bool {
        interactive && page == captionPage && page == presentedPage() &&
            availableMenu.contains(slot) && !(PortraitMenu.read(menuPreference) ?? PortraitMenu()).hidden.contains(slot)
    }
    private func menuButton(_ slot:PortraitMenu.Item,_ page:PortraitPageOwner,_ icon:String,
                            title:String? = nil,action:@escaping () -> Void) -> some View {
        Button(title ?? slot.title,systemImage:icon) {
            guard validMenu(slot,page) else { return }
            action()
        }.accessibilityIdentifier("portrait-more-" + slot.rawValue)
    }
    @ViewBuilder private func shortMenuItem(_ slot:PortraitMenu.Item,_ page:PortraitPageOwner) -> some View {
        switch slot {
        case .clean:
            if let clean = menuActions.clean { menuButton(slot,page,"rectangle",action:clean) }
        case .lock:
            if let lock = menuActions.lock { menuButton(slot,page,"lock.fill",action:lock) }
        case .details:
            menuButton(slot,page,"text.bubble",title:"视频详情与评论",action:details)
        case .summary:
            menuButton(slot,page,"sparkles",title:"AI 视频总结") { open(.summary,from:page) }
        case .landscape:
            if let landscape = menuActions.landscape {
                menuButton(slot,page,menuActions.horizontal ? "rectangle.portrait" : "iphone.landscape",
                           title:menuActions.horizontal ? "退出横屏" : "横屏播放",action:landscape)
            }
        case .screenshot:
            menuButton(slot,page,"camera.viewfinder",title:frameTicket == nil ? "截取当前画面" : "正在截图…") {
                captureFrame(page)
            }.disabled(frameTicket != nil)
        case .notInterested:
            if let reject = menuActions.reject {
                menuButton(slot,page,menuActions.rejected ? "eye" : "eye.slash",
                           title:menuActions.rejected ? "取消不感兴趣" : "不感兴趣",action:reject)
            }
        case .settings:
            menuButton(slot,page,"slider.horizontal.3") { open(.settings,from:page) }
        case .danmaku:
            let enabled = bullets
            menuButton(slot,page,"text.bubble",title:enabled ? "关闭弹幕" : "开启弹幕") {
                guard bullets == enabled else { return }
                bullets.toggle()
                if !bullets { engine.invalidateBulletTouch() }
            }
        case .send:
            menuButton(slot,page,"paperplane") { open(.send) }
        case .style:
            if let style = menuActions.style { menuButton(slot,page,"slider.horizontal.3",action:style) }
        case .dislike: dislike
        case .previous:
            if let previous = menuActions.previous { menuButton(slot,page,"backward.end",action:previous) }
        case .next:
            if let next = menuActions.next { menuButton(slot,page,"forward.end",action:next) }
        case .episodes:
            menuButton(slot,page,"rectangle.stack",title:episodeLabel,action:episodes)
        case .chapters:
            let chapters = engine.chapters
            menuButton(slot,page,"list.bullet.rectangle",title:"视频章节 · \(chapters.count)") {
                openChapters(page,chapters)
            }.accessibilityIdentifier("portrait-more-chapters")
        case .heatmap: progressEntries
        case .subtitles:
            if !PortraitProgressPolicy.Captions.options(engine.subtitles.tracks).isEmpty,
               engine.subtitles.primary != nil || engine.subtitles.secondary != nil {
                captionChoices(page)
            } else {
                menuButton(slot,page,"captions.bubble",title:"字幕设置与导入") { open(.captions,from:page) }
            }
        case .translation:
            PlaybackVoiceMenu(engine:engine) { validMenu(slot,page) }
        default: EmptyView()
        }
    }
    private var more:some View {
        let key = source?.key
        let session = engine.subtitles.identity
        let page = captionPage
        return Menu {
            if let page {
                let menu = PortraitMenu.read(menuPreference) ?? PortraitMenu()
                ForEach(menu.visible(availableMenu),id:\.self) { slot in
                    shortMenuItem(slot,page)
                }
                Button("编辑竖屏更多菜单",systemImage:"list.bullet.indent") {
                    open(.editor,from:page)
                }.disabled(!interactive).accessibilityIdentifier("portrait-more-editor")
                Divider()
            }
            if let item = source,engine.detailConfirmed,item.episode == 0,item.aid > 0,item.cid > 0,!engine.offline {
                Button("视频简介",systemImage:"text.alignleft") {
                    guard interactive,key == source?.key,session == engine.subtitles.identity else { return }
                    introduction()
                }.disabled(!interactive).accessibilityIdentifier("portrait-introduction")
            }
            if source != nil {
                if !privateMode,PlayerNearbyUI.available(engine,key:key,library:library) {
                    Button(PlayerNearbyUI.title,systemImage:PlayerNearbyUI.icon) {
                        guard interactive,key == source?.key,session == engine.subtitles.identity else { return }
                        open(.nearby)
                    }.disabled(!interactive).accessibilityIdentifier("portrait-more-nearby")
                }
                if engine.compatible {
                    Button("恢复原线路") {
                        if accessible,key == source?.key,session == engine.subtitles.identity { engine.returnFromMP4() }
                    }
                } else {
                    // Voice selection is a reorderable entry above. Keep
                    // codec, CDN and bitrate available when translation is hidden.
                    VideoCodecMenu(engine:engine)
                    PlaybackCDNMenu(engine:engine)
                    if let audio = engine.trackMenu,!engine.audioOptions.isEmpty {
                        Menu {
                            PlaybackAudioChoices(engine:engine,menu:audio) {
                                interactive && page != nil && page == captionPage
                            }
                        } label: {
                            Label("音质 · " + (engine.audioName ?? "选择音轨"),systemImage:"waveform")
                        }.disabled(engine.changingLanguage || engine.confirmingLanguage || engine.storySwitching)
                    }
                    if engine.canTryMP4 {
                        Button("兼容播放 · 公开 MP4") {
                            if accessible,key == source?.key,session == engine.subtitles.identity,
                               engine.canTryMP4 { engine.switchToMP4() }
                        }
                    }
                }
                Button {
                    if interactive,key == source?.key,session == engine.subtitles.identity { enhance() }
                } label: { Label("画质增强",systemImage:"wand.and.stars") }.disabled(!interactive)
            }
            engagementSettings
            Menu("资料库与分享",systemImage:"square.and.arrow.up") { VideoMenu(item:profile) }
        } label: {
            Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44)
        }.menuOrder(.fixed).accessibilityLabel("更多操作")
    }
    private var tools:some View {
        let page = captionPage
        let chapters = engine.chapters
        let subtitleOn = page != nil && engine.subtitles.mode != .off && !engine.subtitles.tracks.isEmpty
        return ScrollView(.horizontal) {
            HStack(spacing:1) {
                if chapterPosition != 0,let page,let chapter = ChapterBar.current(at:engine.surfaceClock,chapters:chapters) {
                    Button {
                        guard interactive,page == captionPage else { return }
                        openChapters(page,chapters)
                    } label: {
                        Label { Text(verbatim:chapter.text).lineLimit(1).truncationMode(.tail) }
                              icon: { Image(systemName:"list.bullet.rectangle") }
                            .frame(maxWidth:136,minHeight:48).padding(.horizontal,6)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("当前章节，\(chapter.text)")
                    .accessibilityHint("打开视频章节列表")
                    .accessibilityIdentifier("portrait-current-chapter")
                }
                icon(engine.userMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                     name:engine.userMuted ? "取消静音" : "静音",active:engine.userMuted) {
                    if interactive { engine.setUserMute(!engine.userMuted) }
                }
                if let media = source,media.episodeHidesBullets != true {
                    icon(bullets ? "text.bubble.fill" : "text.bubble",name:bullets ? "关闭弹幕" : "开启弹幕",active:bullets) {
                        guard interactive else { return }
                        bullets.toggle()
                        if !bullets { engine.invalidateBulletTouch() }
                    }
                    .accessibilityValue(bullets ? "已开启" : "已关闭")
                    if !privateMode,!engine.offline,media.aid > 0,media.cid > 0 {
                        let continuing = library.account.flatMap { engine.postingTarget(for:media,user:$0.id) }
                            .map { portraitComposer.hasText($0,bv:media.bv) } ?? false
                        icon("square.and.pencil",name:continuing ? "继续编辑弹幕" : "发送弹幕",active:continuing) { open(.send) }
                            .accessibilityIdentifier("player_send_danmaku")
                    }
                }
                icon(subtitleOn ? "captions.bubble.fill" : "captions.bubble",name:"字幕与语言",active:subtitleOn) {
                    open(.captions,from:page)
                }
                .disabled(page == nil)
                .accessibilityIdentifier("portrait-caption-settings")
                .accessibilityValue(page == nil ? "等待当前视频" : (subtitleOn ? "已开启" : "已关闭"))
                speed
                quality
            }.font(.subheadline)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize,axes:.horizontal)
        .frame(height:48)
        .disabled(!interactive)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:3) {
            if source != nil { MissingSoundMenu(engine:engine) }
            VStack(alignment:.leading,spacing:3) { metadata }
                .padding(.trailing,64)
            HStack(spacing:4) {
                playback.layoutPriority(1)
                tools
            }
        }
        .padding(.horizontal,12)
        .padding(.top,22)
        .padding(.bottom,4)
        .frame(maxWidth:.infinity,alignment:.leading)
        .buttonStyle(.plain)
        .tint(.white)
        .foregroundStyle(.white)
        .shadow(color:.black.opacity(0.4),radius:2,y:1)
        .background(LinearGradient(colors:[.clear,.black.opacity(0.48),.black.opacity(0.8)],
                                   startPoint:.top,endPoint:.bottom).allowsHitTesting(false))
        .padding(.bottom,72)
        .opacity(visible && !modal ? 1 : 0)
        .animation(reducedMotion || steady ? nil : .easeOut(duration:0.16),value:visible)
        .allowsHitTesting(visible && accessible)
        .accessibilityHidden(!visible || !accessible)
        .task(id:captionLoad) { [request = captionLoad] in await load(request) }
        .background { PortraitComposerWindow(reference:editorWindow).allowsHitTesting(false) }
        .sheet(item:$openPanel,onDismiss:{ endSheet(resume:true) }) { panel in sheet(panel) }
        .onChange(of:source?.key) { invalidatePanel() }
        .onChange(of:engine.subtitles.identity) { invalidatePanel() }
        .onChange(of:library.historyScope) { invalidatePanel() }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { invalidatePanel() } }
        .onChange(of:engine.inPictureInPicture) { if engine.inPictureInPicture { invalidatePanel() } }
        .onChange(of:openPanel.map { $0.tool == .send ? ownsEditor($0) : owns($0) }) { _,valid in
            if valid == false { invalidatePanel() }
        }
        .onChange(of:phase) { if phase != .active { editorPause.discard(); cancelFrame() } }
        .onChange(of:interactive) { if !interactive { cancelFrame() } }
        .onDisappear { invalidatePanel(); endSheet(resume:false) }
        .problem($warning)
    }
}
