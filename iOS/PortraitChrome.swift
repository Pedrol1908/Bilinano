// GPL-3.0 · PortraitPlayerChrome, PortraitVideoPager, PortraitDetailSheet.
// The outer pager owns taps, lock/zoom feedback, the bottom timeline and navigation.
import SwiftUI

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

struct PortraitChrome<ProgressEntries:View>:View {
    let engine:Transport
    let item:Media
    @Binding var visible:Bool
    @Binding var modal:Bool
    let enabled:Bool
    let supplement:() -> PortraitPageOwner?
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
    let progressEntries:ProgressEntries

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage("danmaku") private var bullets = true
    @AppStorage("rateOptions") private var rates = ""
    @State private var openPanel:Panel?
    @State private var portraitDraft:DanmakuComposerPolicy.Saved?
    @State private var ownsSheet = false
    @State private var reload:UInt = 0
    @State private var warning:String?

    private enum Tool:Equatable { case captions,send }
    private struct Panel:Identifiable {
        let id = UUID()
        let tool:Tool
        let media:Media
        let captions:UUID
        let scope:HistoryScope
        let loan:UUID?
        let composer:DanmakuComposerPolicy.Visit?
    }
    private struct Load:Equatable {
        let owner:PortraitPageOwner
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
    private var captionLoad:Load? {
        // PortraitPageSupplement loads one player-info response for captions
        // and chapters. A shared, initialized empty directory is reusable too.
        guard !engine.offline,engine.ready,!engine.subtitles.initialized,
              let owner = supplement(),owner.slot == item.key,owner.key == source?.key,
              owner.loan == engine.portraitLoan?.id else { return nil }
        return Load(owner:owner,reload:reload)
    }
    private func load(_ request:Load?) async {
        guard !Task.isCancelled,let request,let current = source,request == captionLoad else { return }
        do {
            let info = try await engine.playerInfo(for:current)
            guard !Task.isCancelled,request == captionLoad else { return }
            engine.setPlayerDetails(info,for:request.owner.key)
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled,request == captionLoad else { return }
            engine.missingPlayerDetails(for:request.owner.key)
        }
    }
    private func owns(_ panel:Panel) -> Bool {
        !library.privacy.locked && panel.scope == library.historyScope &&
        panel.loan == engine.portraitLoan?.id &&
        panel.media.key == source?.key && panel.captions == engine.subtitles.identity &&
        !engine.inPictureInPicture && !engine.requestingPicture
    }
    private func open(_ tool:Tool) {
        guard interactive,openPanel == nil,let media = source else { return }
        var composer:DanmakuComposerPolicy.Visit?
        if tool == .send {
            guard !engine.offline,media.episodeHidesBullets != true,media.aid > 0,media.cid > 0 else { return }
            guard let user = library.account?.id else { library.showLogin = true; return }
            guard let target = engine.postingTarget(for:media,user:user),
                  target.scope?.accepts(library.historyScope,loggedIn:user) == true else {
                warning = engine.bulletSendingRestriction ?? "当前分 P 暂时无法发送弹幕"
                return
            }
            composer = .init(source:target,portrait:true)
        }
        let value = Panel(tool:tool,media:media,captions:engine.subtitles.identity,
                          scope:library.historyScope,loan:engine.portraitLoan?.id,composer:composer)
        ownsSheet = true
        modal = true
        openPanel = value
    }
    private func forgetDraft() {
        openPanel = nil
        warning = nil
        portraitDraft = nil
    }
    private func endSheet() {
        guard ownsSheet else { return }
        ownsSheet = false
        modal = false
    }
    @ViewBuilder private func sheet(_ panel:Panel) -> some View {
        PrivacyGate {
            if owns(panel) {
                switch panel.tool {
                case .captions:
                    CaptionPanel(engine:engine,item:panel.media) {
                        if owns(panel) { reload &+= 1 }
                    }
                case .send:
                    if let visit = panel.composer {
                        SendBullet(item:panel.media,engine:engine,visit:visit,
                            restored:portraitDraft?.restore(for:visit.source),changed:{ draft in
                                guard openPanel?.id == panel.id,owns(panel) else { return }
                                portraitDraft = .init(source:visit.source,draft:draft)
                            },finish:{ _ in
                                guard openPanel?.id == panel.id else { return }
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
        if let text = engine.audienceText(audience) {
            Label(text,systemImage:"person.2").font(.caption.monospacedDigit())
                .lineLimit(1).foregroundStyle(.white.opacity(0.9))
                .accessibilityIdentifier("portrait-online-count")
        }
        if !heading.isEmpty {
            PortraitChromeTitle(title:heading).id(item.key + "|" + heading)
        }
        if let episodeLabel,!episodeLabel.isEmpty {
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
        let moving = engine.playing || engine.buffering
        let elapsed = source == nil ? "--:--" : clock(engine.clock)
        let total = source == nil || engine.duration <= 0 ? "--:--" : clock(engine.duration)
        return HStack(spacing:0) {
            Button {
                guard accessible else { return }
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
    private var more:some View {
        let key = source?.key
        let session = engine.subtitles.identity
        return Menu {
            if let item = source,engine.detailConfirmed,item.episode == 0,item.aid > 0,item.cid > 0,!engine.offline {
                Button("视频简介",systemImage:"text.alignleft") {
                    guard interactive,key == source?.key,session == engine.subtitles.identity else { return }
                    introduction()
                }.disabled(!interactive).accessibilityIdentifier("portrait-introduction")
            }
            if source != nil {
                if engine.compatible {
                    Button("恢复原线路") {
                        if accessible,key == source?.key,session == engine.subtitles.identity { engine.returnFromMP4() }
                    }
                } else {
                    TrackControls(engine:engine)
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
                progressEntries
            }
            dislike
            VideoMenu(item:profile)
        } label: {
            Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44)
        }.accessibilityLabel("更多操作")
    }
    private var tools:some View {
        let subtitleOn = engine.subtitles.mode != .off && !engine.subtitles.tracks.isEmpty
        return ScrollView(.horizontal) {
            HStack(spacing:1) {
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
                    if !engine.offline,media.aid > 0,media.cid > 0 {
                        icon("square.and.pencil",name:"发送弹幕") { open(.send) }
                    }
                }
                icon(subtitleOn ? "captions.bubble.fill" : "captions.bubble",name:"字幕与语言",active:subtitleOn) {
                    open(.captions)
                }
                .accessibilityValue(subtitleOn ? "已开启" : "已关闭")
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
        .sheet(item:$openPanel,onDismiss:endSheet) { panel in sheet(panel) }
        .onChange(of:source?.key) { forgetDraft() }
        .onChange(of:engine.subtitles.identity) { forgetDraft() }
        .onChange(of:library.historyScope) { forgetDraft() }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { forgetDraft() } }
        .onChange(of:engine.inPictureInPicture) { if engine.inPictureInPicture { openPanel = nil } }
        .onDisappear { openPanel = nil; endSheet() }
        .problem($warning)
    }
}
