// GPL-3.0 · FullscreenPlayerOverlay, VideoPlayerSectionPolicy and BottomControlBar.
import UIKit
import AVKit
import SwiftUI

// A menu can stay open across a part change, a player replacement or a
// receiver handoff. Never route an old action to the current item by index.
@MainActor private struct NativeChapterVisit {
    private let key:String
    private let pair:UUID?
    private let session:UUID?
    private weak var owner:FullscreenTools?
    private weak var item:AVPlayerItem?
    private let chapters:[Chapter]
    let list:NativeChapterList
    init?(_ engine:Transport) {
        guard let source = engine.source,!engine.chapters.isEmpty else { return nil }
        let table = NativeChapterList(engine.chapters,duration:engine.surfaceDuration)
        guard !table.rows.isEmpty else { return nil }
        list = table
        key = source.key
        pair = engine.logPair
        session = engine.dlna.sessionID
        owner = engine.fullscreenTools
        item = engine.player.currentItem
        chapters = engine.chapters
    }
    private func valid(_ engine:Transport) -> Bool {
        guard let owner,engine.fullscreenTools === owner,
              engine.inFullScreen,engine.ready,!engine.busy,!engine.live,!engine.audioOnly,
              !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
              engine.error == nil,!engine.storySwitching,engine.storyPrompt == nil,
              engine.source?.key == key,engine.logPair == pair,engine.dlna.sessionID == session,
              engine.surfaceSeekable,engine.chapters == chapters else { return false }
        if session != nil { return engine.dlna.active }
        guard let item else { return false }
        return engine.player.currentItem === item
    }
    func canPresent(_ engine:Transport) -> Bool {
        session == nil && engine.customScreen == nil && !engine.dlna.active && valid(engine)
    }
    func jump(_ row:NativeChapterList.Row,in engine:Transport) {
        guard valid(engine),list.mayJump(row,in:engine.chapters,duration:engine.surfaceDuration) else { return }
        if list.current(engine.surfaceClock)?.id != row.id,
           UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false {
            UIImpactFeedbackGenerator(style:.light).impactOccurred()
        }
        // Re-selecting the current chapter restarts it at the original fractional timestamp.
        engine.jumpChapter(row.chapter)
    }
}

@MainActor private struct NativeChapterPanel:View {
    let engine:Transport
    let visit:NativeChapterVisit
    @Environment(\.dismiss) private var dismiss
    @AppStorage("chapterPosition") private var position = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    private var ribbon:some View {
        ChapterRibbon(engine:engine,segments:engine.chapters)
    }
    private func entry(_ row:NativeChapterList.Row,active:Bool) -> some View {
        Button {
            if visit.canPresent(engine) { visit.jump(row,in:engine) }
            dismiss()
        } label: {
            HStack(spacing:12) {
                if !engine.offline,!row.chapter.image.isEmpty,!typeSize.isAccessibilitySize {
                    Cover(row.chapter.image).frame(width:80,height:45).clipShape(.rect(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:5) {
                    Text(row.chapter.text).font(.body.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .fixedSize(horizontal:false,vertical:true)
                    Text(Format.clock(row.from) + " – " + Format.clock(row.to))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength:4)
                if active {
                    Image(systemName:"waveform").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("native-chapter-row-\(row.id)")
    }
    var body:some View {
        let active = visit.list.current(engine.surfaceClock)?.id
        let visible = visit.canPresent(engine)
        NavigationStack {
            ScrollViewReader { proxy in
                VStack(spacing:0) {
                    if visible,position == 2 { ribbon }
                    List(visit.list.rows) { row in
                        entry(row,active:row.id == active).id(row.id)
                    }
                    .listStyle(.plain)
                    .onAppear {
                        // Only auto-scroll at entry. Do not pull a reader away from another chapter.
                        if let target = visit.list.focus(engine.surfaceClock) { proxy.scrollTo(target,anchor:.center) }
                    }
                    if visible,position == 1 { ribbon }
                }
                .navigationTitle("视频章节")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("关闭") { dismiss() }.accessibilityIdentifier("native-chapters-close")
                    }
                    ToolbarItemGroup(placement:.topBarTrailing) {
                        Button {
                            if let active { proxy.scrollTo(active,anchor:.center) }
                        } label: { Label("定位当前章",systemImage:"scope") }
                        .disabled(active == nil).accessibilityIdentifier("native-chapters-locate")
                        ChapterPlacementMenu()
                    }
                }
            }
        }
        .disabled(!visible)
        .onChange(of:visible,initial:true) { _,available in if !available { dismiss() } }
    }
}

// BottomControlBar.TRANSLATION, AudioQualitySelectionMenu and PlayerEpisodeMenu.
// The native menu contains snapshots. An action must still own the exact
// request that was displayed, even when the AVPlayerItem has not changed.
private typealias NativeSelection = FullscreenMenu.Selection
private extension FullscreenMenu.Selection {
    @MainActor init(_ engine:Transport) {
        self.init(visit:engine.nativeToolVisit,tracks:engine.trackMenu,voice:engine.voiceMenu,
                  output:engine.outputRevision,tier:engine.pendingTier?.id,part:engine.pendingPartToken,
                  retry:engine.partRetry?.id,confirming:engine.confirmingLanguage)
    }
    @MainActor func accepts(_ engine:Transport) -> Bool {
        self == Self(engine) && engine.ready && !engine.busy && !engine.storySwitching &&
            engine.error == nil && !engine.inPictureInPicture && !engine.requestingPicture
    }
}

// SwiftUI observes the actual request stages while AVKit owns the player.
// A successful audio/voice change may install a new pair in the same visit.
// Keep the panel, but bind every new row to the replacement pair.
@MainActor private struct NativeSelectionPanel:View {
    let engine:Transport
    let origin:FullscreenMenu.Visit
    let playback:UUID?
    let output:UUID
    let episodes:Bool
    let active:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    private var valid:Bool {
        guard let current = engine.nativeToolVisit,engine.nativeToolOwner === library,
              current.scope == origin.scope,current.seat == origin.seat,
              current.key == origin.key,current.aid == origin.aid,
              engine.outputRevision == output else { return false }
        if episodes { return current == origin && engine.hasEpisodePanel }
        return playback != nil && playback == engine.trackMenu?.visit && !engine.checkingMP4
    }
    private func accepts(_ selection:NativeSelection) -> Bool {
        phase == .active && valid && active() && selection.accepts(engine)
    }
    var body:some View {
        Group {
            if valid {
                if episodes,engine.offline {
                    CachedEpisodePanel(engine:engine,active:{ valid && active() },close:{ dismiss() })
                } else if episodes { EpisodePanel(engine:engine) }
                else { tracks }
            } else { Color.clear }
        }
        .disabled(phase != .active)
        .onChange(of:valid,initial:true) { _,value in if !value { dismiss() } }
    }
    private var tracks:some View {
        let selection = NativeSelection(engine)
        let changing = engine.changingLanguage || engine.confirmingLanguage
        let switching = engine.pendingPartToken != nil
        return NavigationStack {
            List {
                if let progress = engine.pendingPartProgress {
                    Section {
                        HStack {
                            ProgressView()
                            Text(progress.title)
                            Spacer()
                            Button("取消") {
                                if accepts(selection) { engine.cancelPartRequest(progress.id) }
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                if let voice = engine.voiceOptions { voices(voice,selection:selection,blocked:switching) }
                if let menu = selection.tracks,!engine.audioOptions.isEmpty {
                    Section(engine.audioName.map { "音质 · " + $0 } ?? "选择声音") {
                        if let message = engine.audioHint {
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                        }
                        PlaybackAudioChoices(engine:engine,menu:menu,prepare:{ accepts(selection) })
                            .disabled(changing || switching)
                    }
                }
                qualities(selection,blocked:changing || switching)
            }
            .navigationTitle("画质与声音").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("native-tracks-close")
                }
            }
        }
    }
    private func voices(_ voice:AdaptiveVideoPolicy.VoiceOptions,selection:NativeSelection,blocked:Bool) -> some View {
        Section("配音") {
            HStack {
                if voice.requested != nil || selection.confirming { ProgressView() }
                Text(voice.title).font(.subheadline)
            }.accessibilityElement(children:.combine).accessibilityIdentifier("native-voice-status")
            if let title = voice.cancelTitle {
                Button(title,systemImage:"xmark.circle") {
                    guard accepts(selection),engine.voiceOptions?.menu == voice.menu else { return }
                    engine.changeLanguage(voice.current,menu:voice.menu)
                }.accessibilityIdentifier("native-voice-cancel")
            }
            ForEach(voice.choices) { option in
                let checked = voice.current == option.id
                let loading = voice.requested == option.id
                Button {
                    guard accepts(selection),engine.voiceOptions?.menu == voice.menu else { return }
                    engine.changeLanguage(option.id,menu:voice.menu)
                } label: {
                    HStack {
                        Text(verbatim:option.name)
                        Spacer()
                        if checked { Image(systemName:"checkmark") }
                        if loading { Text("切换中").font(.caption) }
                    }
                }
                .disabled(blocked || checked || loading || selection.confirming)
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
        }
    }
    @ViewBuilder private func qualities(_ selection:NativeSelection,blocked:Bool) -> some View {
        let rows = engine.qualityMenu
        if !rows.isEmpty {
            Section("清晰度 · " + engine.qualityControlTitle) {
                if let pending = engine.pendingTier {
                    HStack {
                        ProgressView()
                        Text(pending.stage.rawValue)
                        Spacer()
                        Button("取消获取") {
                            if accepts(selection) { engine.stopFetchingTier(pending.id) }
                        }.buttonStyle(.bordered).accessibilityIdentifier("native-quality-cancel")
                    }
                }
                ForEach(rows) { row in
                    let checked = engine.qualitySelected(row)
                    Button {
                        guard accepts(selection) else { return }
                        engine.selectQuality(row,pair:selection.visit?.pair)
                    } label: {
                        HStack {
                            Text(engine.qualityActionTitle(row))
                            Spacer()
                            if checked { Image(systemName:"checkmark") }
                        }
                    }
                    .disabled(blocked || !row.selectable || engine.pendingTier?.quality == row.id)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
            }
        }
    }
}

// Own only the recognizers and controls that we install on the presentation
// controller. Leave AVKit's transport, dismissal and accessibility views intact.
@MainActor final class FullscreenTools:NSObject,UIGestureRecognizerDelegate {
    private let engine:Transport
    var captionHit:((UITouch) -> Bool)?
    var chapterHit:((UITouch) -> NativeChapterTouch?)?
    var visibilityChanged:((Bool) -> Void)?
    private var chapterPress:(NativeChapterTouch,NativeChapterVisit)?
    private let track = UIPanGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()
    private let reveal = UITapGestureRecognizer()
    private let button = UIButton(type:.system)
    private weak var chapterHost:UIViewController?
    private weak var chapterSheet:UIViewController?
    private var nativeDraft:DanmakuComposerPolicy.Saved?
    private var nativeStyle:DanmakuComposerPolicy.SendStyle?
    private var draftVisit:FullscreenMenu.Visit?
    private var nativePanelID:UUID?
    private var laterWork:Task<Void,Never>?
    private let dim = UIView()
    private var hide:Task<Void,Never>?
    private var mode:ScreenDrag? {
        didSet { levelFeedback = PlayerGestureLevel() }
    }
    private var episodeStart:(id:UUID,size:CGSize,reversed:Bool,parts:Bool)?
    private var episodeCover:UIView?
    private var previewRow:String?
    private var thresholdReached = false
    private var anchor:Double = 0
    private var key:String?
    private var dragReceiver:UUID?
    private var timelineScrub:UUID?
    private func endTimelineScrub() {
        guard let token = timelineScrub else { return }
        timelineScrub = nil
        engine.endBulletScrub(token)
    }
    private var pressing = false
    private var pressVisit:PlayerGestureVisit?
    private var pressToken:UUID?
    var acceptsHold:(() -> Bool)?
    private var canHold:Bool {
        engine.ready && !engine.busy && !engine.live && !engine.audioOnly && !engine.usingProjection &&
            !engine.player.isExternalPlaybackActive && !engine.dlna.active && !engine.dlna.busy &&
            !engine.controlsLocked && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.storySwitching && engine.storyPrompt == nil && engine.error == nil &&
            engine.selectedBullet == nil && engine.dragPreview == nil && !engine.bulletScrubbing &&
            !UIAccessibility.isVoiceOverRunning && acceptsHold?() != false &&
            UserDefaults.standard.object(forKey:"holdToSpeed") as? Bool != false
    }
    func updateHeldPress() {
        if pressing && (!canHold || pressVisit?.current(hold.view,engine:engine) != true ||
                        !engine.heldRate.owns(pressToken)) {
            cancelHeldPress()
        }
    }
    func cancelHeldPress() {
        finishPress(cancelled:true)
        pressVisit = nil
    }
    private var startedLocked = false
    private var origin = CGPoint.zero
    private var beganAt:TimeInterval = 0
    private var lastApply:TimeInterval = 0
    private var lastFeedback:TimeInterval = 0
    private var slideMode = 1
    private var speedSlide = LongPressSlide()
    private var previewRate:Float = 2
    private var initial:Float = 2
    private var canLock = false
    private var pendingSpeed:Task<Void,Never>?
    private var lastStep:Int?
    private let selection = UISelectionFeedbackGenerator()
    private let majorImpact = UIImpactFeedbackGenerator(style:.light)
    private let limitImpact = UIImpactFeedbackGenerator(style:.medium)
    private var levelFeedback = PlayerGestureLevel()
    private var gestureHaptics:Bool {
        UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false
    }
    private func stepFeedback() {
        if gestureHaptics { selection.selectionChanged() }
    }
    private func updateLevel(_ kind:PlayerGestureLevel.Kind,level:Double,ended:Bool) {
        let percent = PlayerFeedback.percentage(level)
        let value:PlayerFeedback = kind == .volume ?
            .volume(percent,muted:engine.userMuted,raw:level) : .brightness(percent,raw:level)
        engine.showFeedback(value,seconds:ended ? 0.28 : nil)
        guard !ended,gestureHaptics else { levelFeedback = PlayerGestureLevel(); return }
        let prefs = UserDefaults.standard
        let glass = prefs.object(forKey:"glass") as? Bool != false &&
            prefs.object(forKey:"playerGlass") as? Bool != false &&
            !UIAccessibility.isReduceTransparencyEnabled && !UIAccessibility.isDarkerSystemColorsEnabled
        let now = Int(ProcessInfo.processInfo.systemUptime * 1000)
        switch levelFeedback.sample(level,kind:kind,glass:glass,ms:now) {
        case .tick: selection.selectionChanged()
        case .major: majorImpact.impactOccurred()
        case .boundary:
            if glass { limitImpact.impactOccurred() } else { majorImpact.impactOccurred() }
        case nil: break
        }
    }

    init(engine:Transport) { self.engine = engine }
    func mount(_ host:UIView,overlay:UIView?) {
        // attachChoices passes the presentation controller's root view.
        chapterHost = host.next as? UIViewController
        if let overlay {
            dim.frame = overlay.bounds
            dim.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            dim.isUserInteractionEnabled = false
            dim.backgroundColor = .black
            dim.alpha = 0
            if overlay === engine.customScreen,let video = overlay.subviews.first {
                overlay.insertSubview(dim,aboveSubview:video)
            } else { overlay.insertSubview(dim,at:0) }
        }
        button.setImage(UIImage(systemName:"slider.horizontal.3"),for:.normal)
        button.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        button.tintColor = .white
        button.layer.cornerRadius = 22
        button.accessibilityIdentifier = "full-screen-tools"
        button.accessibilityLabel = "全屏播放设置"
        button.accessibilityValue = String(format:"%g×",engine.rate)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children:[UIDeferredMenuElement.uncached { [weak self] reply in
            guard let self else { reply([]); return }
            self.showTools()
            reply(self.actions())
        }])
        button.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo:host.safeAreaLayoutGuide.trailingAnchor,constant:-12),
            button.centerYAnchor.constraint(equalTo:host.centerYAnchor,constant:-48),
            button.heightAnchor.constraint(equalToConstant:44),button.widthAnchor.constraint(equalToConstant:44)
        ])
        track.maximumNumberOfTouches = 1
        track.addTarget(self,action:#selector(drag(_:)))
        hold.minimumPressDuration = 0.42
        hold.allowableMovement = 12
        hold.addTarget(self,action:#selector(press(_:)))
        reveal.addTarget(self,action:#selector(revealed(_:)))
        for gesture in [track,hold,reveal] as [UIGestureRecognizer] {
            if gesture === track,host === engine.customScreen { continue }
            gesture.delegate = self
            gesture.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
            gesture.cancelsTouchesInView = false
            host.addGestureRecognizer(gesture)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(voiceOverChanged(_:)),
            name:UIAccessibility.voiceOverStatusDidChangeNotification,object:nil)
        showTools()
    }
    @objc private func voiceOverChanged(_ note:Notification) {
        guard button.superview != nil else { return }
        // If VoiceOver starts after the timeout, restore the actual UIButton.
        // Turning it off restarts the ordinary hide timer.
        showTools()
    }
    func suppressSingleFinger(_ active:Bool) {
        if active {
            cancelEpisode()
            mode = nil
            endTimelineScrub()
            cancelHeldPress()
            engine.showFeedback(nil)
        }
        track.isEnabled = !active
        hold.isEnabled = !active
        reveal.isEnabled = !active
    }
    func unmount() {
        visibilityChanged = nil
        chapterHit = nil
        chapterPress = nil
        if let sheet = chapterSheet,sheet.presentingViewController != nil,!sheet.isBeingDismissed {
            sheet.dismiss(animated:false)
        }
        chapterSheet = nil
        chapterHost = nil
        clearNativeSession()
        NotificationCenter.default.removeObserver(self,name:UIAccessibility.voiceOverStatusDidChangeNotification,object:nil)
        cancelEpisode()
        endTimelineScrub()
        mode = nil
        cancelHeldPress()
        acceptsHold = nil
        hide?.cancel()
        engine.showFeedback(nil)
        for gesture in [track,hold,reveal] as [UIGestureRecognizer] { gesture.view?.removeGestureRecognizer(gesture) }
        for view in [button,dim] as [UIView] { view.removeFromSuperview() }
    }
    @objc private func revealed(_ gesture:UITapGestureRecognizer) {
        defer { chapterPress = nil }
        guard let (press,visit) = chapterPress else { showTools(); return }
        // The visible strip only opens the list. A row in the list owns
        // the seek, after validating the original item and chapter table.
        guard gesture.state == .ended,button.isHidden,press.released(gesture,engine:engine),
              visit.canPresent(engine) else { return }
        presentChapters(visit)
    }
    func hideForViewportGesture() {
        guard !UIAccessibility.isVoiceOverRunning,!button.isHidden else { return }
        hide?.cancel()
        button.isHidden = true
        visibilityChanged?(false)
    }
    @objc func showTools() {
        hide?.cancel()
        button.accessibilityValue = String(format:"%g×",engine.rate)
        let needsSound = engine.missingVideoSound
        button.setImage(UIImage(systemName:needsSound ? "speaker.slash.fill" : "slider.horizontal.3"),for:.normal)
        button.accessibilityLabel = needsSound ? "选择声音与全屏播放设置" : "全屏播放设置"
        button.isHidden = engine.storyPrompt != nil || engine.live || engine.controlsLocked
        visibilityChanged?(!button.isHidden)
        let selection = UserDefaults.standard.integer(forKey:"playerControlsTimeout")
        guard !UIAccessibility.isVoiceOverRunning,
              let delay = PlayerSurfacePolicy.controlDelay(selection,defaultSeconds:5) else { return }
        hide = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            // Keep the control reachable while paused, at the end or during
            // buffering. Count a fresh interval once playback resumes.
            while let playback = self?.engine, !playback.playing || playback.buffering {
                do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
                guard self?.engine.playing == true,self?.engine.buffering == false else { continue }
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled,!UIAccessibility.isVoiceOverRunning else { return }
            self?.button.isHidden = true
            self?.visibilityChanged?(false)
        }
    }
    private func hint(_ value:String,symbol:String = "clock") {
        engine.showFeedback(.message(value,symbol))
    }
    private func actions() -> [UIMenuElement] {
        let entry = engine.source?.key
        let pair = engine.logPair
        let item = engine.player.currentItem.map { ObjectIdentifier($0) }
        let receiver = engine.dlna.sessionID
        func action(_ title:String,checked:Bool = false,run:@escaping @MainActor (Transport)->Void) -> UIAction {
            UIAction(title:title,state:checked ? .on : .off) { [weak self] _ in
                guard let self,self.engine.fullscreenTools === self,self.engine.source?.key == entry,
                      self.engine.logPair == pair,self.engine.dlna.sessionID == receiver,
                      self.engine.player.currentItem.map({ ObjectIdentifier($0) }) == item,
                      self.engine.storyPrompt == nil,!self.engine.controlsLocked,self.engine.inFullScreen else { return }
                run(self.engine)
                self.button.accessibilityValue = String(format:"%g×",self.engine.rate)
                self.showTools()
            }
        }
        let selection = NativeSelection(engine)
        func selectable(_ title:String,checked:Bool = false,run:@escaping @MainActor (Transport)->Void) -> UIAction {
            action(title,checked:checked) { owner in
                guard selection.accepts(owner) else {
                    owner.showFeedback(.message("播放状态已变化，请重新打开菜单","arrow.clockwise"))
                    return
                }
                run(owner)
            }
        }
        var result:[UIMenuElement] = []
        if let choice = engine.partRecoveryChoices {
            result.append(action(engine.retryLabel) {
                $0.retryPartReturn(choice,requested:false)
            })
            result.append(action(choice.previousTitle + " · 按当前设置和默认配音播放") {
                $0.retryPartReturn(choice,requested:false,defaults:true)
            })
            result.append(action("重新打开 " + choice.requestedTitle) {
                $0.retryPartReturn(choice,requested:true)
            })
        } else if engine.canRetryPlayback {
            result.append(action(engine.retryLabel) { $0.retry() })
        }
        if let prompt = engine.audioContinueAction {
            result.append(action("用" + prompt.label + "继续播放") { $0.answerAudioContinue(prompt,resume:true) })
            result.append(action("保持暂停") { $0.answerAudioContinue(prompt,resume:false) })
        }
        if engine.canLeaveCache { result.append(action("改用在线播放") { $0.leaveCache() }) }
        if engine.compatible { result.append(action("恢复原线路") { $0.returnFromMP4() }) }
        if engine.canTryMP4 { result.append(action("兼容播放 · 公开 MP4") { $0.switchToMP4() }) }
        guard engine.ready,!engine.live else { return result }
        if engine.heldRate.locked,let prior = engine.heldRate.previous {
            result.append(action(String(format:"解除锁速 · 恢复 %g×",prior)) { $0.releaseSpeed(force:true) })
        }
        if !engine.audioOnly,!engine.usingProjection,!engine.dlna.active {
            let selected = engine.playbackCompletion
            let order = engine.nearbyVideoOrder
            let shuffled = order?.shuffled == true
            var modes:[UIMenuElement] = CompletionChoice.displayOrder.map { mode in
                let active = !shuffled && selected == mode
                let option = action(mode.title,checked:active) {
                    if $0.nearbyVideoOrder == order { $0.chooseCompletion(mode) }
                }
                if active { option.attributes.insert(.disabled) }
                return option
            }
            if let order {
                let option = action("随机播放",checked:shuffled) {
                    if $0.nearbyVideoOrder == order { $0.chooseNearbyShuffle() }
                }
                if shuffled { option.attributes.insert(.disabled) }
                modes.insert(option,at:0)
            }
            let title = (order == nil ? "播完后 · " : "本次接力 · ") + (shuffled ? "随机" : selected.compact)
            result.append(UIMenu(title:title,children:modes))
        }
        let rates = RateChoices.display(RateChoices.menu(),current:engine.rate)
        result.append(UIMenu(title:"播放倍速",children:rates.map { speed in
            let item = action(String(format:"%g×",speed),checked:engine.rate == speed) { $0.speed(speed) }
            if engine.rate == speed { item.attributes.insert(.disabled) }
            return item
        }))
        if !engine.compatible && !engine.usingProjection && !engine.checkingMP4 {
            let qualities = engine.qualityMenu
            if let visit = selection.visit,selection.tracks != nil,
               !qualities.isEmpty || !engine.audioOptions.isEmpty || engine.voiceOptions != nil {
                // A panel always reads the current request. Opening it after
                // a stage update is safe even if the menu's labels are old.
                let panel = action("画质与声音") { [weak self] _ in
                    self?.presentSelection(visit,episodes:false)
                }
                panel.image = UIImage(systemName:"slider.horizontal.3")
                let summary:[String?] = [engine.qualityControlTitle,engine.audioName]
                panel.subtitle = engine.pendingPartProgress?.title ?? engine.voiceOptions?.title ??
                    summary.compactMap { $0 }.joined(separator:" · ")
                result.append(panel)
            }
            if !qualities.isEmpty,!engine.dlna.active,!engine.dlna.busy {
                let pair = engine.logPair
                var entries:[UIMenuElement] = qualities.map { row in
                    let selected = engine.qualitySelected(row)
                    let entry = selectable(engine.qualityActionTitle(row),checked:selected) { $0.selectQuality(row,pair:pair) }
                    if !row.selectable || engine.changingLanguage || engine.confirmingLanguage ||
                        engine.pendingTier?.quality == row.id { entry.attributes.insert(.disabled) }
                    return entry
                }
                if let pending = engine.pendingTier {
                    entries.insert(selectable("取消获取画质 · " + pending.stage.rawValue) { $0.stopFetchingTier(pending.id) },at:0)
                }
                result.append(UIMenu(title:"清晰度",children:entries))
            }
            let cdn = engine.cdnOptions
            var routes:[UIMenuElement] = []
            if engine.canSetPlaybackCDN {
                let preferred = PlaybackCDNPreference.saved()
                let settings = PlaybackCDNPreference.choices.map { choice in
                    action(choice.title,checked:choice == preferred) { $0.setPlaybackCDN(choice,for:pair) }
                }
                routes.append(UIMenu(title:"下次载入 · " + preferred.title,children:settings))
            }
            if let identity = cdn.first?.identity {
                routes.append(action("切换到下一条线路") { $0.chooseNextCDN(identity) })
                for row in cdn {
                    routes.append(action(row.title,checked:row.current) { $0.chooseCDN(row) })
                }
            }
            if !routes.isEmpty { result.append(UIMenu(title:"播放线路 · CDN",children:routes)) }
            if let menu = engine.trackMenu,engine.codecOptions.count > 1 {
                result.append(UIMenu(title:"首选视频编码",children:engine.codecOptions.map { option in
                    selectable(option.title,checked:option == engine.currentCodec) { $0.changeCodec(option,menu:menu) }
                }))
            }
            if let menu = engine.trackMenu,!engine.audioOptions.isEmpty {
                let choices:[UIMenuElement] = engine.audioMenuRows(menu).map { row in
                    let choice = selectable(row.title,checked:row.selected) { owner in
                        guard row.enabled,!owner.changingLanguage,!owner.confirmingLanguage,
                              owner.audioMenuRows(menu).contains(row) else { return }
                        owner.selectSound(row.id,menu:menu)
                    }
                    if !row.summary.isEmpty { choice.subtitle = row.summary }
                    if !row.enabled || engine.changingLanguage || engine.confirmingLanguage {
                        choice.attributes.insert(.disabled)
                    }
                    return choice
                }
                let name = engine.audioName.map { "音质 · " + $0 } ?? "音质"
                result.append(UIMenu(title:engine.missingVideoSound ? "选择声音" : name,children:choices))
            }
            if let voice = engine.voiceOptions {
                var choices:[UIMenuElement] = []
                if let title = voice.cancelTitle {
                    choices.append(selectable(title) { owner in
                        guard !owner.confirmingLanguage,owner.voiceOptions?.menu == voice.menu else { return }
                        owner.changeLanguage(voice.current,menu:voice.menu)
                    })
                }
                for option in voice.choices {
                    let selected = option.id == voice.current
                    let pending = option.id == voice.requested
                    let choice = selectable(option.name,checked:selected) { owner in
                        guard !selected,!pending,!owner.confirmingLanguage,owner.voiceOptions?.menu == voice.menu else { return }
                        owner.changeLanguage(option.id,menu:voice.menu)
                    }
                    if pending { choice.subtitle = "切换中" }
                    if selected || pending || engine.confirmingLanguage { choice.attributes.insert(.disabled) }
                    choices.append(choice)
                }
                result.append(UIMenu(title:voice.title,children:choices))
            }
        }
        if let visit = NativeChapterVisit(engine) {
            let list = visit.list
            let current = list.current(engine.surfaceClock)?.id
            let rows:[UIMenuElement] = list.rows.map { row in
                let title = Format.clock(row.from) + "  " + row.chapter.text
                return action(title,checked:row.id == current) { owner in
                    visit.jump(row,in:owner)
                }
            }
            let quick = pagedMenu("视频章节",rows)
            if chapterHost != nil,visit.canPresent(engine) {
                let panel = action("图文章节 · \(rows.count) 节") { [weak self] _ in
                    self?.presentChapters(visit)
                }
                panel.image = UIImage(systemName:"list.bullet.rectangle")
                var items:[UIMenuElement] = [panel]
                items.append(contentsOf:quick.children)
                result.append(UIMenu(title:"视频章节",children:items))
            } else { result.append(quick) }
        }
        let subtitles = engine.subtitles
        if subtitles.primary != nil || subtitles.secondary != nil {
            let modes = CaptionMode.allCases.filter { (!$0.first || subtitles.primary != nil) && (!$0.second || subtitles.secondary != nil) }
            var options:[UIMenuElement] = modes.map { mode in
                action(mode.label,checked:subtitles.mode == mode) { $0.subtitles.display(mode) }
            }
            let locked = CaptionPlacementPolicy.locked()
            options.append(action("锁定字幕位置",checked:locked) { _ in
                UserDefaults.standard.set(!locked,forKey:CaptionPlacementPolicy.lockKey)
            })
            options.append(action("恢复字幕位置") { owner in
                UserDefaults.standard.set(0.0,forKey:CaptionPlacementPolicy.preference(portrait:owner.portraitPager))
            })
            result.append(UIMenu(title:"字幕",children:options))
        }
        let bullets = UserDefaults.standard.object(forKey:"danmaku") as? Bool ?? true
        result.append(action(bullets ? "关闭弹幕" : "开启弹幕") { _ in UserDefaults.standard.set(!bullets,forKey:"danmaku") })
        if engine.offline,engine.hasEpisodePanel,let visit = selection.visit {
            result.append(action("缓存播放列表") { [weak self] _ in
                self?.presentSelection(visit,episodes:true)
            })
        }
        if let source = engine.source,engine.episodeGuide.available {
            let current = engine.episodeGuide.location(source,collection:true)
            let request = engine.pendingPartToken
            if let progress = engine.pendingPartProgress {
                result.append(selectable(progress.title + " · 取消") { $0.cancelPartRequest(progress.id) })
            } else if let ticket = engine.partRetry {
                result.append(selectable("重试 " + ticket.title) { $0.retryPart(ticket) })
            }
            if engine.canReverseParts {
                let reversed = engine.reversedParts
                result.append(selectable("分 P 倒序播放",checked:reversed) {
                    if $0.canReverseParts,$0.reversedParts == reversed { $0.flipParts() }
                })
            }
            let status = EpisodeGuide.PartStatus(source:source,pending:engine.pendingPartCID,failed:engine.partRetry?.target)
            let sections = engine.episodeGuide.menuGroups(reverseSeason:engine.reversedSeason,
                recent:engine.recentSeason,current:current,reverseParts:engine.reversedParts)
            var groups:[UIMenuElement] = sections.map { section in
                let active = engine.episodeGuide.current(source,collection:section.id >= 0)?.id
                let rows:[UIMenuElement] = section.cards(nested:engine.regularEpisodes).map { card in
                    let entries:[UIMenuElement] = card.rows.map { row in
                        let label = card.rows.count > 1 ? row.partTitle : row.number + "  " + row.title
                        let mark = status?.marker(for:row.item)
                        let entry = selectable(label,checked:row.id == active) { owner in
                            if active == row.id { owner.cancelPartRequest(request) }
                            else if mark == .failed,let retry = owner.partRetry { owner.retryPart(retry) }
                            else if mark != .loading { owner.selectEpisode(row) }
                        }
                        if mark == .loading {
                            entry.subtitle = engine.pendingPartProgress?.title ?? "载入中"
                            entry.attributes.insert(.disabled)
                        } else if mark == .failed { entry.subtitle = "加载失败 · 点按重试" }
                        return entry
                    }
                    if entries.count > 1 { return pagedMenu(card.first.item.title,entries) }
                    return entries[0]
                }
                return pagedMenu(section.name,rows)
            }
            if !engine.offline,let visit = selection.visit {
                let browse = action("搜索与定位选集") { [weak self] _ in
                    self?.presentSelection(visit,episodes:true)
                }
                browse.image = UIImage(systemName:"list.bullet.rectangle")
                browse.subtitle = engine.pendingPartProgress?.title ?? engine.partRetry.map { "重试 " + $0.title }
                groups.insert(browse,at:0)
            }
            result.append(UIMenu(title:"选集与合集",children:groups))
        }
        result.append(UIMenu(title:"画面比例",children:FrameMode.menu.map { option in
            action(option.title,checked:engine.frameMode == option) { $0.selectFrame(option) }
        }))
        let extras = nativeActions()
        if !extras.isEmpty { result.append(UIMenu(title:"视频与弹幕",children:extras)) }
        result.append(action("锁定全屏操作") { $0.lockControls(true) })
        return result
    }
    func clearNativeSession() {
        nativePanelID = nil
        nativeStyle = nil
        nativeDraft = nil
        draftVisit = nil
        laterWork?.cancel()
        laterWork = nil
    }
    private func nativeActions() -> [UIMenuElement] {
        guard let visit = engine.nativeToolVisit,let library = engine.nativeToolOwner,
              let media = engine.source,chapterHost?.viewIfLoaded?.window != nil,
              engine.fullscreenTools === self else { return [] }
        if draftVisit != visit { clearNativeSession(); draftVisit = visit }
        let defaults = UserDefaults.standard
        let hidden = defaults.bool(forKey:"privateMode")
        let layout = FullscreenMenu.read(defaults.string(forKey:FullscreenMenu.key) ?? "") ?? FullscreenMenu()
        let available = layout.nativeItems(media,visit:visit,offline:engine.offline,privateMode:hidden,
            pool:engine.poolPage != nil,clip:engine.clipSession != nil,
            canReload:!engine.compatible && !engine.checkingMP4 && !engine.changingLanguage)
        let saved = library.later.contains { $0.id == media.id }
        let revision = library.laterRevision
        let muted = engine.userMuted
        let guest = library.account == nil
        func row(_ title:String,_ run:@escaping @MainActor (FullscreenTools,Library) -> Void) -> UIAction {
            UIAction(title:title) { [weak self] _ in
                guard let self,self.engine.fullscreenTools === self,self.engine.nativeToolVisit == visit,
                      self.draftVisit == visit,let owner = self.engine.nativeToolOwner,UIApplication.shared.applicationState == .active,
                      self.chapterSheet == nil,self.chapterHost?.viewIfLoaded?.window != nil,
                      UserDefaults.standard.bool(forKey:"privateMode") == hidden else { return }
                run(self,owner)
            }
        }
        var result:[UIMenuElement] = []
        if !hidden,let menu = BpxPlayerActions(engine,library) {
            let entries:[UIMenuElement] = menu.choices.map { choice in
                let option = row(choice.title) { host,owner in
                    guard let panel = menu.select(choice,engine:host.engine,library:owner) else { return }
                    host.presentNative(.playerExtension(panel),visit:visit)
                }
                option.image = UIImage(systemName:choice.icon)
                return option
            }
            result.append(UIMenu(title:"播放器扩展",image:UIImage(systemName:"puzzlepiece.extension"),children:entries))
        }
        if !hidden,PlayerNearbyUI.available(engine,key:media.key,library:library),
           defaults.object(forKey:PlayerHeaderItem.handoff.rawValue) as? Bool != false {
            let nearby = row(PlayerNearbyUI.title) { host,owner in
                host.presentNearby(visit:visit,library:owner)
            }
            nearby.image = UIImage(systemName:PlayerNearbyUI.icon)
            result.append(nearby)
        }
        if !hidden,!engine.offline,media.episodeHidesBullets != true,
           engine.bulletSendingRestriction == nil,!layout.hidden.contains(.pool) {
            if guest {
                result.append(row("登录后发送弹幕") { host,_ in host.presentNative(.login,visit:visit) })
            } else if let user = library.account?.id,let source = engine.postingTarget(for:media,user:user) {
                let continuing = nativeDraft?.restore(for:source).text.trimmed.isEmpty == false
                result.append(row(continuing ? "继续编辑弹幕" : "发送弹幕") { host,owner in
                    guard owner.account?.id == user,
                          host.engine.postingTarget(for:media,user:user) == source else { return }
                    host.presentNative(.compose(.init(source:source)),visit:visit)
                })
            }
        }
        for action in available {
            switch action {
            case .volume:
                result.append(row(muted ? "取消静音" : "静音") { host,_ in
                    if host.engine.userMuted == muted { host.engine.setUserMute(!muted) }
                })
            case .watchLater:
                let title = guest ? "登录后加入稍后再看" : (saved ? "移出稍后再看" : "加入稍后再看")
                result.append(row(title) { host,owner in
                    if guest { host.presentNative(.login,visit:visit); return }
                    guard host.laterWork == nil else { return }
                    host.laterWork = Task { @MainActor [weak host,weak owner] in
                        defer { if !Task.isCancelled { host?.laterWork = nil } }
                        guard !Task.isCancelled,let host,let owner,host.engine.nativeToolVisit == visit,
                              host.engine.fullscreenTools === host,host.engine.nativeToolOwner === owner,
                              UIApplication.shared.applicationState == .active,
                              !UserDefaults.standard.bool(forKey:"privateMode"),
                              !owner.changing.contains(media.id),owner.laterRevision == revision,
                              owner.later.contains(where:{ $0.id == media.id }) == saved else { return }
                        await owner.setLater(media,add:!saved)
                        guard !Task.isCancelled,host.engine.nativeToolVisit == visit,
                              !UserDefaults.standard.bool(forKey:"privateMode"),
                              owner.later.contains(where:{ $0.id == media.id }) != saved else { return }
                        host.hint(saved ? "已移出稍后再看" : "已加入稍后再看",symbol:"checkmark.circle")
                    }
                })
            case .reload:
                result.append(row(action.title) { host,_ in host.engine.reloadFullscreenVideo(pair:visit.pair) })
            case .report:
                if let url = visit.reportURL {
                    result.append(row("举报视频 · 打开哔哩哔哩") { _,_ in UIApplication.shared.open(url) })
                }
            default:
                let tool = FullscreenTool(action:action,key:visit.key,account:visit.scope.session,
                    cover:CreatorAppearance.image(media.cover),clip:action == .clip ? engine.clipSession : nil,
                    native:visit)
                result.append(row(action.title) { host,_ in host.presentNative(.menu(tool),visit:visit) })
            }
        }
        return result
    }
    var acceptsCanvasTouch:Bool {
        guard let host = chapterHost,host.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              !host.isBeingDismissed,!host.isBeingPresented,host.presentedViewController == nil,
              chapterSheet == nil,engine.fullscreenTools === self,engine.nativeToolVisit != nil,
              !pressing,mode == nil,!engine.heldRate.pressing,engine.dragPreview == nil else { return false }
        return true
    }
    func offerButton(_ target:BasNavigation,press:FullscreenBulletPool.CanvasPress) {
        guard acceptsCanvasTouch,press.visit == engine.nativeToolVisit,press.page == engine.poolPage,
              press.seek == engine.seekRevision else { return }
        guard !engine.offline,!press.page.source.offline,!UserDefaults.standard.bool(forKey:"privateMode") else {
            hint("离线或无痕播放时不可打开弹幕链接",symbol:"lock")
            return
        }
        let visit = press.visit
        if draftVisit != visit { clearNativeSession(); draftVisit = visit }
        let origin = BasNavigation.Origin(media:visit.key,scope:visit.scope,revision:press.page.revision,seek:press.seek)
        presentNative(.button(.init(target:target,origin:origin),press.page),visit:visit)
    }
    func presentBullet(_ selection:BulletSelection) {
        guard acceptsCanvasTouch,let visit = selection.native,visit == engine.nativeToolVisit,
              engine.claimPoolFocus(selection) else { return }
        if draftVisit != visit { clearNativeSession(); draftVisit = visit }
        presentNative(.bullet(selection),visit:visit)
    }
    private func presentNative(_ destination:NativePlaybackPanel.Destination,visit:FullscreenMenu.Visit) {
        guard let host = chapterHost,let scene = host.viewIfLoaded?.window?.windowScene,!host.isBeingDismissed,
              scene.activationState == .foregroundActive,
              chapterSheet == nil,host.presentedViewController == nil,engine.fullscreenTools === self,
              engine.nativeToolVisit == visit,let library = engine.nativeToolOwner,let source = engine.source else { return }
        // Two successive composers can share the same player, video and
        // account. A closing controller must not change its successor's draft.
        let token = UUID()
        nativePanelID = token
        var saved:DanmakuComposerPolicy.Draft?
        if case .compose(let composer) = destination,draftVisit == visit {
            let style = DanmakuComposerPolicy.SendStyle.read()
            nativeStyle = style
            saved = style.restore(nativeDraft,for:composer.source)
        }
        let screen = NativePlaybackPanel(engine:engine,visit:visit,video:source,destination:destination,
            active:{ [weak self] in
                guard let self else { return false }
                return self.engine.fullscreenTools === self && self.draftVisit == visit && self.nativePanelID == token
            },activeWindow:{ [weak scene] in
                guard let scene,scene.activationState == .foregroundActive else { return nil }
                return scene.session.persistentIdentifier
            },restored:saved,draft:{ [weak self] latest in
                guard let self,self.nativePanelID == token,self.engine.fullscreenTools === self,
                      self.draftVisit == visit,self.engine.nativeToolVisit == visit,
                      !UserDefaults.standard.bool(forKey:"privateMode") else { return }
                if let latest {
                    let style = DanmakuComposerPolicy.SendStyle(latest.draft)
                    if style != self.nativeStyle { style.save(); self.nativeStyle = style }
                }
                self.nativeDraft = latest
            })
        let panel = UIHostingController(rootView:screen.environment(library))
        panel.modalPresentationStyle = .pageSheet
        panel.sheetPresentationController?.prefersGrabberVisible = true
        chapterSheet = panel
        host.present(panel,animated:true)
    }
    private func presentNearby(visit:FullscreenMenu.Visit,library:Library) {
        guard let host = chapterHost,host.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              chapterSheet == nil,host.presentedViewController == nil,!host.isBeingDismissed,
              engine.fullscreenTools === self,engine.nativeToolVisit == visit,engine.nativeToolOwner === library,
              PlayerNearbyUI.available(engine,key:engine.source?.key,library:library) else { return }
        let panel = UIHostingController(rootView:NearbyPanel().environment(library))
        panel.modalPresentationStyle = .pageSheet
        panel.sheetPresentationController?.prefersGrabberVisible = true
        chapterSheet = panel
        host.present(panel,animated:true)
    }
    private func presentSelection(_ visit:FullscreenMenu.Visit,episodes:Bool) {
        guard let host = chapterHost,let scene = host.viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive,!host.isBeingDismissed,
              host.presentedViewController == nil,chapterSheet == nil,
              engine.fullscreenTools === self,engine.nativeToolVisit == visit,
              let library = engine.nativeToolOwner,
              (episodes ? engine.hasEpisodePanel : (engine.trackMenu != nil && !engine.checkingMP4)) else { return }
        let token = UUID()
        nativePanelID = token
        let screen = NativeSelectionPanel(engine:engine,origin:visit,playback:engine.trackMenu?.visit,
            output:engine.outputRevision,episodes:episodes,active:{ [weak self,weak scene] in
                guard let self,let scene,scene.activationState == .foregroundActive else { return false }
                return self.nativePanelID == token && self.engine.fullscreenTools === self &&
                    self.chapterHost?.viewIfLoaded?.window?.windowScene === scene &&
                    self.chapterSheet?.isBeingDismissed == false
            })
        let panel = UIHostingController(rootView:screen.environment(library))
        panel.modalPresentationStyle = .pageSheet
        if let sheet = panel.sheetPresentationController {
            sheet.detents = [.medium(),.large()]
            sheet.prefersGrabberVisible = true
        }
        chapterSheet = panel
        host.present(panel,animated:true)
    }
    private func presentChapters(_ visit:NativeChapterVisit) {
        guard let host = chapterHost,host.viewIfLoaded?.window != nil,!host.isBeingDismissed,
              chapterSheet == nil,host.presentedViewController == nil,engine.fullscreenTools === self,
              visit.canPresent(engine) else { return }
        let panel = UIHostingController(rootView:NativeChapterPanel(engine:engine,visit:visit))
        panel.modalPresentationStyle = .pageSheet
        if let sheet = panel.sheetPresentationController {
            sheet.detents = [.medium(),.large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersEdgeAttachedInCompactHeight = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        chapterSheet = panel
        host.present(panel,animated:true)
    }
    private func pagedMenu(_ title:String,_ rows:[UIMenuElement]) -> UIMenu {
        if rows.count <= 50 { return UIMenu(title:title,children:rows) }
        let ranges:[UIMenuElement] = stride(from:0,to:rows.count,by:50).map { index in
            let end = min(index+50,rows.count)
            return UIMenu(title:"\(index+1) – \(end)",children:Array(rows[index..<end]))
        }
        return UIMenu(title:title,children:ranges)
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        if gestureRecognizer === reveal { chapterPress = nil }
        if gestureRecognizer === hold {
            guard hold.numberOfTouches == 0 else { cancelHeldPress(); return false }
            pressVisit = nil
        }
        if isSpeedGuideTouch(touch) { return false }
        if gestureRecognizer === track || gestureRecognizer === hold {
            if captionHit?(touch) == true { return false }
        }
        var node = touch.view
        while let view = node {
            if view is UIControl { return false }
            if chapterHit != nil,view is UITextView || view.accessibilityTraits.contains(.button) ||
                view.accessibilityTraits.contains(.adjustable) { return false }
            node = view.superview
        }
        if let press = chapterHit?(touch) {
            guard gestureRecognizer === reveal,gestureRecognizer.numberOfTouches == 0,
                  !UIAccessibility.isVoiceOverRunning,button.isHidden,
                  let visit = NativeChapterVisit(engine),visit.canPresent(engine) else { return false }
            chapterPress = (press,visit)
        }
        if gestureRecognizer === hold {
            guard canHold,!engine.heldRate.pressing,mode == nil,
                  let visit = PlayerGestureVisit(hold.view,engine:engine) else { return false }
            pressVisit = visit
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
        gestureRecognizer === reveal
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard engine.inFullScreen,!engine.controlsLocked,!engine.inPictureInPicture,engine.storyPrompt == nil,!engine.storySwitching,let view = gesture.view else { return false }
        if gesture === reveal { return !engine.live }
        guard engine.ready,!engine.live,gesture.numberOfTouches == 1 else { return false }
        let size = view.bounds.size
        let point = gesture.location(in:view)
        let delta = gesture === track ? track.translation(in:view) : .zero
        let x = point.x-delta.x,y = point.y-delta.y
        guard ScreenDrag.accepts(x:x,y:y,width:size.width,height:size.height) else { return false }
        let prefs = UserDefaults.standard
        if gesture === hold {
            return canHold && mode == nil && engine.playing && !engine.buffering &&
                !engine.heldRate.pressing && pressVisit?.current(view,engine:engine) == true
        }
        guard !pressing,prefs.object(forKey:"screenDrags") as? Bool != false else { return false }
        mode = ScreenDrag.mode(x:x,width:size.width,dx:delta.x,dy:delta.y,switchEpisodes:engine.episodeSwipeID != nil)
        if mode == .seek { return engine.surfaceSeekable }
        if engine.dlna.active { return mode == .episode }
        return mode != nil
    }
    var swipeKey:String? {
        guard engine.inFullScreen,engine.ready,!engine.live,!engine.controlsLocked,!engine.inPictureInPicture,
              engine.storyPrompt == nil,!engine.storySwitching,engine.error == nil,!pressing,
              UserDefaults.standard.object(forKey:"screenDrags") as? Bool != false else { return nil }
        return engine.source?.key
    }
    func customDrag(_ action:ScreenDrag,state:UIGestureRecognizer.State,point:CGPoint,delta:CGPoint) {
        guard let host = engine.customScreen else { endTimelineScrub(); mode = nil; return }
        if state == .began { mode = action }
        applyDrag(host,state:state,point:point,delta:delta)
    }
    @objc private func drag(_ gesture:UIPanGestureRecognizer) {
        guard let view = gesture.view else { return }
        applyDrag(view,state:gesture.state,point:gesture.location(in:view),delta:gesture.translation(in:view))
    }
    private func applyDrag(_ view:UIView,state:UIGestureRecognizer.State,point:CGPoint,delta:CGPoint) {
        defer {
            if state == .ended || state == .cancelled || state == .failed {
                endTimelineScrub()
                self.mode = nil
            }
        }
        guard let mode else { return }
        if state == .cancelled || state == .failed {
            cancelEpisode()
            engine.showFeedback(nil)
            return
        }
        if state == .began {
            endTimelineScrub()
            guard mode != .seek || engine.surfaceSeekable else { self.mode = nil; return }
            dragReceiver = engine.dlna.sessionID
            if mode == .seek,dragReceiver == nil { timelineScrub = engine.beginBulletScrub() }
            key = engine.source?.key
            lastStep = nil
            switch mode {
            case .seek: anchor = engine.surfaceClock
            case .volume: anchor = Double(engine.volume)
            case .shade: anchor = 1 - dim.alpha
            case .episode:
                guard let id = engine.episodeSwipeID else { self.mode = nil; return }
                episodeStart = (id,view.bounds.size,engine.reversedSeason,engine.reversedParts)
            }
        }
        if mode == .seek,dragReceiver == nil,timelineScrub.map({ engine.ownsBulletScrub($0) }) != true {
            timelineScrub = nil
            self.mode = nil
            return
        }
        guard dragReceiver == engine.dlna.sessionID,key == engine.source?.key,engine.ready,
              !engine.inPictureInPicture,!engine.controlsLocked,engine.storyPrompt == nil else {
            cancelEpisode()
            endTimelineScrub()
            self.mode = nil; engine.showFeedback(nil)
            return
        }
        let size = view.bounds.size
        switch mode {
        case .episode:
            moveEpisode(view,drag:delta.y,ended:state == .ended)
        case .seek:
            let fixed = UserDefaults.standard.integer(forKey:"fixedSwipeSeconds")
            guard let target = ScreenDrag.target(start:anchor,duration:engine.surfaceDuration,dx:delta.x,width:size.width,fixed:fixed) else { return }
            let cancel = ScreenDrag.cancel(x:point.x,y:point.y,width:size.width,height:size.height)
            if !cancel,lastStep != Int(target) { stepFeedback(); lastStep = Int(target) }
            if view === engine.customScreen {
                engine.dragPreview = cancel || state == .ended ? nil : target
                if cancel { hint("松手取消",symbol:"xmark.circle") } else if engine.feedback != nil { engine.showFeedback(nil) }
            } else { hint(cancel ? "松手取消" : Format.clock(Int(target)) + " / " + Format.clock(Int(engine.surfaceDuration))) }
            if state == .ended,!cancel,ScreenDrag.commit(start:anchor,target:target) {
                #if DEBUG && targetEnvironment(simulator)
                PlayerContacts.record("seek \(anchor) -> \(target) dx \(delta.x)")
                #endif
                engine.surfaceSeek(target,session:dragReceiver)
            }
        case .volume:
            let level = max(0,min(1,anchor-delta.y/max(1,size.height)))
            engine.adjustVolume(Float(level)-engine.volume)
            updateLevel(.volume,level:level,ended:state == .ended)
        case .shade:
            let level = max(PlayerGestureLevel.Kind.brightness.minimum,min(1,anchor-delta.y/max(1,size.height)))
            dim.alpha = 1-level
            updateLevel(.brightness,level:level,ended:state == .ended)
        }
    }
    func cancelEpisode() {
        guard episodeStart != nil || episodeCover != nil else { return }
        episodeCover?.removeFromSuperview()
        episodeCover = nil
        previewRow = nil
        thresholdReached = false
        episodeStart = nil
        if mode == .episode { mode = nil }
        engine.slideEpisode(0)
        engine.showFeedback(nil)
    }
    private func moveEpisode(_ view:UIView,drag:CGFloat,ended:Bool) {
        guard let start = episodeStart,start.id == engine.episodeSwipeID,
              start.size == view.bounds.size,start.reversed == engine.reversedSeason,start.parts == engine.reversedParts,
              let source = engine.source,swipeKey == source.key,drag.isFinite else {
            cancelEpisode()
            return
        }
        let up = drag < 0
        let row = engine.episodeGuide.swipeTarget(current:source,forward:up,reverseSeason:start.reversed,reverseParts:start.parts)
        let motion = EpisodeSwipeMotion(drag:Double(drag),height:Double(start.size.height),hasTarget:row != nil)
        if ended {
            cancelEpisode()
            if motion.commit,let row,start.id == engine.episodeSwipeID { engine.selectEpisode(row) }
            return
        }
        let reduced = UIAccessibility.isReduceMotionEnabled || UserDefaults.standard.bool(forKey:"reduceMotion")
        let offset = CGFloat(motion.offset)
        if view === engine.customScreen { engine.slideEpisode(reduced ? 0 : motion.offset) }
        if thresholdReached != motion.commit {
            thresholdReached = motion.commit
            if thresholdReached { stepFeedback() }
        }
        let identity = up ? "next:" : "previous:"
        let preview = identity + (row?.id ?? "end")
        if previewRow != preview {
            episodeCover?.removeFromSuperview()
            episodeCover = nil
            previewRow = preview
            engine.showFeedback(nil)
            if let row,!reduced {
                let cover = row.cover.or(row.item.cover).or(source.cover)
                let incoming = UIHostingConfiguration {
                    ZStack(alignment:up ? .topLeading : .bottomLeading) {
                        Cover(cover)
                        VStack(alignment:.leading,spacing:4) {
                            Text((up ? "下一集" : "上一集") + "  ·  " + row.number).font(.caption.bold())
                            Text(row.title).font(.headline).lineLimit(1)
                        }
                        .padding(.horizontal,20).padding(.vertical,12)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .foregroundStyle(.white).background(.black.opacity(0.70))
                    }.background(Color.black).ignoresSafeArea()
                }.margins(.all,0).makeContentView()
                incoming.isUserInteractionEnabled = false
                incoming.accessibilityElementsHidden = true
                view.addSubview(incoming)
                episodeCover = incoming
            }
        }
        if let episodeCover {
            episodeCover.frame = view.bounds.offsetBy(dx:0,dy:offset + (up ? start.size.height : -start.size.height))
        } else {
            let boundary = up ? "已是最后一集" : "已是第一集"
            let label = row.map { (motion.commit ? "松手切换 · " : "") + $0.title } ?? boundary
            hint(label,symbol:up ? "chevron.up" : "chevron.down")
        }
    }
    @objc private func press(_ gesture:UILongPressGestureRecognizer) {
        movePress(gesture,inline:false)
    }
    func stopInlinePress(cancelled:Bool) {
        finishPress(cancelled:cancelled)
    }
    func movePress(_ gesture:UILongPressGestureRecognizer,inline:Bool) {
        guard let view = gesture.view,canHold else { cancelHeldPress(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let point = gesture.location(in:view)
        let prefs = UserDefaults.standard
        if gesture.state == .began {
            if inline { pressVisit = PlayerGestureVisit(view,engine:engine) }
            guard !pressing,!engine.heldRate.pressing,gesture.numberOfTouches == 1,
                  pressVisit?.current(view,engine:engine) == true else { cancelHeldPress(); return }
            pressing = true
            startedLocked = engine.heldRate.locked
            pressToken = engine.heldRate.token
            origin = point
            beganAt = now
            lastApply = 0
            lastFeedback = 0
            slideMode = prefs.object(forKey:"holdSlide") as? Int ?? 1
            initial = RateChoices.hold(prefs.object(forKey:"holdRate") == nil ? 2 : prefs.float(forKey:"holdRate"))
            pendingSpeed?.cancel()
            pendingSpeed = nil
            speedSlide = LongPressSlide()
            previewRate = initial
            canLock = prefs.bool(forKey:"holdLock")
            stepFeedback()
        }
        guard pressing else { return }
        guard pressVisit?.current(view,engine:engine) == true,
              gesture.state == .began || engine.heldRate.owns(pressToken) else { cancelHeldPress(); return }
        guard gesture.state == .began || gesture.state == .changed,gesture.numberOfTouches == 1 else {
            finishPress(cancelled:gesture.state != .ended)
            return
        }
        let dx = point.x-origin.x,dy = point.y-origin.y
        if startedLocked {
            guard engine.heldRate.locked else { finishPress(); return }
            if ScreenDrag.unlock(startX:origin.x,width:view.bounds.width,dy:dy,elapsed:now-beganAt,inline:inline) {
                finishPress(force:true)
                stepFeedback()
            } else { hint("右侧长按 1 秒下滑解锁",symbol:"lock.fill") }
            return
        }
        if engine.heldRate.locked { return }
        if gesture.state == .began {
            engine.beginSpeedGuide()
            engine.pressSpeed(initial)
            pressToken = engine.heldRate.token
            guard engine.heldRate.owns(pressToken) else { cancelHeldPress(); return }
            lastApply = now
            lastFeedback = now
            engine.showFeedback(.speed(initial,temporary:true,lockable:canLock),seconds:nil)
            return
        }
        guard engine.heldRate.pressing else { finishPress(); return }
        let locking = canLock && ScreenDrag.lock(startY:origin.y,y:point.y,height:view.bounds.height,inline:inline)
        let sliding = speedSlide.sliding
        if let target = speedSlide.target(dx:dx,dy:dy,lockable:canLock,mode:slideMode,base:initial) {
            let changed = abs(target-previewRate) > 0.001
            if changed || sliding != speedSlide.sliding {
                // The readout follows the finger even while playback waits
                // for its next update, as in LongPressSlideSpeedSessionState.
                engine.showFeedback(.speed(target,temporary:true,lockable:canLock,sliding:speedSlide.sliding),seconds:nil)
            }
            if changed {
                previewRate = target
                let anchor = LongPressSlide.anchor(target)
                if slideMode != 2 || anchor || now-lastFeedback >= LongPressSlide.hapticDelay {
                    stepFeedback()
                    lastFeedback = now
                }
                pendingSpeed?.cancel()
                pendingSpeed = nil
                let delay = LongPressSlide.applicationDelay - (now-lastApply)
                if slideMode == 2 && !anchor && delay > 0 && !locking {
                    let owner = pressToken
                    pendingSpeed = Task { [weak self,weak view] in
                        do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                        guard !Task.isCancelled,let self,self.pressing,self.previewRate == target,
                              self.pressToken == owner,self.engine.heldRate.owns(owner),
                              self.engine.heldRate.pressing,!self.engine.heldRate.locked else { return }
                        guard self.canHold,self.pressVisit?.current(view,engine:self.engine) == true else {
                            self.cancelHeldPress()
                            return
                        }
                        self.applyPreviewRate()
                    }
                } else { applyPreviewRate() }
            }
        }
        if locking {
            pendingSpeed?.cancel()
            pendingSpeed = nil
            applyPreviewRate()
            engine.lockSpeed()
            if prefs.object(forKey:"holdFeedback") as? Bool != false {
                if prefs.bool(forKey:SpeedHint.hiddenKey) {
                    hint(String(format:"已锁定 %g×",engine.rate),symbol:"lock.fill")
                } else {
                    engine.showFeedback(.speed(engine.rate,temporary:true,lockable:true))
                }
            } else { engine.showFeedback(nil) }
            stepFeedback()
        }
    }
    private func applyPreviewRate() {
        guard abs(engine.rate-previewRate) > 0.001 else { return }
        engine.pressSpeed(previewRate)
        lastApply = ProcessInfo.processInfo.systemUptime
    }
    private func finishPress(force:Bool = false,cancelled:Bool = false) {
        guard pressing else { return }
        pendingSpeed?.cancel()
        pendingSpeed = nil
        pressing = false
        pressVisit = nil
        let owner = pressToken
        pressToken = nil
        guard engine.heldRate.owns(owner) else { return }
        let wasLocked = engine.heldRate.locked
        // The Android end and cancel callbacks both restore a temporary
        // rate. An already committed edge lock survives either callback.
        if cancelled && !wasLocked { engine.cancelSpeedGuide() }
        engine.releaseSpeed(force:force)
        button.accessibilityValue = String(format:"%g×",engine.rate)
        guard !engine.heldRate.locked else { return }
        if wasLocked && UserDefaults.standard.object(forKey:"holdFeedback") as? Bool != false {
            hint(String(format:"解除锁速 · %g×",engine.rate),symbol:"lock.open.fill")
        } else if engine.feedback?.compactSpeed == true {
            engine.showFeedback(nil)
        }
    }
}
