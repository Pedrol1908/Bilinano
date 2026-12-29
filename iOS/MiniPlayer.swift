// GPL-3.0 · MiniPlayerManager, MiniPlayerOverlay, PlayerPipEntryAction.
import SwiftUI
import AVKit
import UIKit.UIGestureRecognizerSubclass

struct MiniSession:Identifiable {
    let id = UUID()
    let engine:Transport
    let scope:HistoryScope
    let origin:String?
    @MainActor init(engine:Transport,scope:HistoryScope,scene:String? = nil) {
        self.engine = engine
        self.scope = scope
        origin = scene ?? engine.miniSceneID
    }
    @MainActor func current(_ library:Library) -> Bool {
        library.mini?.id == id && engine.seat.floating == id && library.activeVideo === engine &&
            scope == library.historyScope && !library.privacy.locked
    }
}

struct MiniResume:Identifiable {
    let id = UUID()
    let session:MiniSession
    let media:Media
    let expanded:Bool
    var rotation:MiniFullscreenRotation? = nil
    var pictureClaim:UUID? = nil
}

// The mini output keeps displaying the same AVPlayer until layout catches
// up. Pass the original orientation to the first expanded host only.
@MainActor final class MiniFullscreenRotation {
    let id = UUID()
    let session:UUID
    let key:String
    weak var scene:UIWindowScene?
    weak var player:AVPlayer?
    weak var item:AVPlayerItem?
    private(set) var restore:UIInterfaceOrientationMask?
    private var consumed = false

    init(_ mini:MiniSession,key:String,scene:UIWindowScene,item:AVPlayerItem) {
        session = mini.id
        self.key = key
        self.scene = scene
        self.player = mini.engine.player
        self.item = item
        restore = scene.effectiveGeometry.interfaceOrientation == .portraitUpsideDown ? .portraitUpsideDown : .portrait
    }
    func take(for current:UIWindowScene?) -> UIWindowScene? {
        guard !consumed,let scene,current == nil || current === scene else { return nil }
        consumed = true
        return scene
    }
    func denied() { restore = nil }
    func cancel() {
        guard !consumed,let scene,let restore,scene.activationState == .foregroundActive else { return }
        consumed = true
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:restore)) { _ in }
    }
}

// Optional keys distinguish a new installation from an old, partial profile.
struct PlaybackExitSelection:DynamicProperty {
    @AppStorage(PlaybackExitBehavior.stopKey) private var stop:Bool?
    @AppStorage(PlaybackExitBehavior.audioKey) private var audio:Bool?
    @AppStorage(PlaybackExitBehavior.modeKey) private var mode:Int?
    var value:PlaybackExitBehavior {
        .read(stop:stop,audio:audio,mode:mode)
    }
}

struct MiniPlaybackSettings:View {
    private var exitSelection = PlaybackExitSelection()
    var body:some View {
        Section {
            Picker("离开播放页时",selection:Binding(get:{ exitSelection.value },set:{ $0.write() })) {
                ForEach(PlaybackExitBehavior.allCases,id:\.self) { option in
                    Text(option.title).tag(option)
                }
            }.accessibilityIdentifier("player-exit-behavior")
            PlaybackAudioFocusToggle()
            AudioBarSettings()
        } footer: {
            Text("启用底部听视频条后，点返回退出普通视频可保留暂停的进度。点播放才会开始收听。隐私模式下不显示。")
            Text(exitSelection.value.detail + " 手动暂停不会因切换模式而恢复。系统画中画需设备支持并允许使用。")
        }
    }
}

struct SessionBackgroundControls:View {
    let engine:Transport
    private var exitSelection = PlaybackExitSelection()
    init(engine:Transport) { self.engine = engine }
    var body:some View {
        if engine.ready,!engine.busy,engine.error == nil,!engine.inPictureInPicture,
           !engine.requestingPicture,let target = engine.backgroundTarget {
            Toggle("本次后台播放",isOn:Binding(
                get:{ engine.temporaryBackground ?? exitSelection.value.background },
                set:{ engine.changeBackground($0,for:target) }))
                .accessibilityIdentifier("player-background-session")
            if engine.temporaryBackground != nil {
                Button("后台播放跟随全局设置") { engine.changeBackground(nil,for:target) }
                    .accessibilityIdentifier("player-background-default")
            }
        }
    }
}

// SleepTimerFinishedDialogHost. Keep a single pending event while the
// app is inactive. The resumed detail has a separate presentation window.
struct SleepFinishedPrompt:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(OfficialVibration.master) private var haptics = true
    var body:some View {
        if let event = library.sleepFinished,event.session == library.historyScope.session,
           phase == .active,!library.privacy.locked,!library.showLogin {
            let player:Transport? = event.listening ? library.listener : library.activeVideo
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { dismiss(event) }
                    .accessibilityHidden(true)
                ViewThatFits(in:.vertical) {
                    dialog(event,player:player)
                    ScrollView { dialog(event,player:player) }
                }
                .frame(maxWidth:340).background(.regularMaterial,in:.rect(cornerRadius:24))
                .padding(20).accessibilityElement(children:.contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { dismiss(event) }
            }.id(event.id)
        }
    }
    private func dismiss(_ event:SleepTimer.Finished) {
        if library.sleepFinished?.id == event.id { library.sleepFinished = nil }
    }
    private func dialog(_ event:SleepTimer.Finished,player:Transport?) -> some View {
        VStack(spacing:16) {
            Image(systemName:"moon.zzz.fill").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
            Text("定时关闭时间已到").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing:8) {
                Text(event.message)
                Text(event.prompt).font(.subheadline).foregroundStyle(.secondary)
            }.multilineTextAlignment(.center)
            Button {
                guard phase == .active,let player,player.canRepeatSleepTimer(event) else { return }
                if haptics { UISelectionFeedbackGenerator().selectionChanged() }
                player.repeatSleepTimer(event)
            } label: {
                Text(event.label).frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent).disabled(player?.canRepeatSleepTimer(event) != true)
                .accessibilityIdentifier("sleep-repeat")
            Button("保持暂停",role:.cancel) { dismiss(event) }.accessibilityIdentifier("sleep-dismiss")
        }.padding(22)
    }
}

extension EnvironmentValues {
    @Entry var miniPresentationOwner:UUID? = nil
}

// Capture the exact scene containing this SwiftUI root. A temporary loss
// of its window during a full-screen presentation is not a disconnection.
private struct MiniWindowProbe:UIViewRepresentable {
    let id:UUID
    let library:Library
    final class Probe:UIView {
        weak var library:Library?
        var id:UUID?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window,let scene = window.windowScene,let id else { return }
            Task { @MainActor [weak self,weak scene,weak window] in
                guard let self,let scene,let window,self.window === window,window.windowScene === scene,
                      let library = self.library else { return }
                guard scene.activationState != .unattached else { return }
                library.attachMiniWindow(id,scene:scene.session.persistentIdentifier,
                    foreground:scene.activationState != .background,key:window.isKeyWindow)
            }
        }
    }
    func makeUIView(context:Context) -> Probe {
        let view = Probe()
        view.library = library
        view.id = id
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ uiView:Probe,context:Context) {}
}

struct MiniPlayerHost:ViewModifier {
    @State private var host = UUID()
    @AppStorage(PlaybackAudioFocus.key) private var audioFocus = true
    @State private var rotation:MiniFullscreenRotation?
    @AppStorage("phoneExpansion") private var phoneDirection = 0
    @AppStorage("paiSurface") private var customSurface = true
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    private var exitSelection = PlaybackExitSelection()
    private func owns(_ session:MiniSession) -> Bool {
        library.miniWindows.owns(host,session:session.id)
    }
    private var destination:Binding<MiniResume?> {
        let expected = library.resumedVideo?.id
        return Binding(get:{
            guard let value = library.resumedVideo,owns(value.session) else { return nil }
            return value
        },set:{ value in
            guard value == nil,let current = library.resumedVideo,current.id == expected,owns(current.session) else { return }
            library.resumedVideo = nil
        })
    }
    func body(content:Content) -> some View {
        content.environment(\.miniPresentationOwner,host)
        .background { MiniWindowProbe(id:host,library:library).allowsHitTesting(false) }
        .overlay {
            if let mini = library.mini,owns(mini),mini.current(library),!library.privacy.enabled || phase == .active {
                MiniOverlay(session:mini,host:host) { full in returnToVideo(mini,full:full) }
                    .id(mini.id)
                    .onGeometryChange(for:CGSize.self) { $0.size } action: { size in
                        guard let rotation,rotation.session == mini.id,let scene = rotation.scene else { return }
                        if size.width > size.height || !waitForLandscape(scene) { finishRotation(rotation) }
                    }
            }
        }
        .task(id:rotation?.id) {
            guard let rotation else { return }
            do { try await Task.sleep(for:.milliseconds(MiniFullscreenRotationPolicy.timeoutMS)) }
            catch { return }
            guard !Task.isCancelled else { return }
            finishRotation(rotation)
        }
        .onChange(of:library.mini?.id) {
            if let rotation,rotation.session != library.mini?.id { cancelRotation() }
        }
        .onChange(of:library.miniWindows.owner) {
            if library.miniWindows.owner != host { cancelRotation() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIScene.didDisconnectNotification)) { note in
            guard let scene = note.object as? UIWindowScene else { return }
            let id = scene.session.persistentIdentifier
            if library.miniWindows.belongs(host,scene:id) { cancelRotation() }
            library.disconnectMiniWindow(id)
        }
        .onReceive(NotificationCenter.default.publisher(for:UIWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? UIWindow,let scene = window.windowScene,
                  scene.activationState == .foregroundActive,
                  library.miniWindows.belongs(host,scene:scene.session.persistentIdentifier) else { return }
            library.miniWindows.activate(host,foreground:true)
        }
        .onDisappear { cancelRotation() }
        .overlay {
            if library.resumedVideo == nil,library.miniHost(host,controls:library.activeVideo) { SleepFinishedPrompt() }
        }
        .fullScreenCover(item:destination) { destination in
            let session = destination.session
            NavigationStack {
                if owns(session),session.scope == library.historyScope,!library.privacy.locked {
                    DetailPlayer(item:destination.media,playlist:session.engine.playlist,
                                 watchLater:session.engine.watchLater,resume:destination,finishRestore:{
                        if owns(session),library.resumedVideo?.id == destination.id { library.resumedVideo = nil }
                    })
                }
            }.environment(\.miniPresentationOwner,host).overlay { SleepFinishedPrompt() }
                .overlay(alignment:.top) { NearbyBanner().environment(library) }
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { invalidate() } }
        .onChange(of:library.historyScope) { invalidate() }
        .onChange(of:audioFocus) {
            // This observes both switches and profile imports. Only the
            // current owner may touch the single AVAudioSession.
            guard library.miniHost(host,controls:library.activeVideo) else { return }
            if let current = library.activeVideo { current.applyAudioFocusPreference() }
            else if library.listener.audioOnly { library.listener.applyAudioFocusPreference() }
        }
        .onChange(of:exitSelection.value) {
            guard library.miniHost(host,controls:library.activeVideo) else { return }
            library.activeVideo?.discardWindowPause()
            library.activeVideo?.applyExitBehavior(exitSelection.value,backgrounded:phase == .background)
            if library.listener.audioOnly {
                library.listener.applyExitBehavior(exitSelection.value,backgrounded:UIApplication.shared.applicationState == .background)
            }
        }
        .onChange(of:phase) { previous,_ in
            let controls = library.miniHost(host,controls:library.activeVideo)
            if phase != .inactive { library.miniWindows.activate(host,foreground:phase == .active) }
            if phase == .background { cancelRotation() }
            guard controls else { return }
            // Inactive can mean a visible split window or Control Center.
            // Only a real departure from the foreground owns a pause.
            if phase == .active {
                // The monotonic alarm may still be queued after suspension.
                // Expire it before considering a foreground playback request.
                if let video = library.activeVideo {
                    video.refreshSleepTimerAfterWake()
                    video.playbackWindowReturned()
                }
            } else if phase == .inactive {
                library.activeVideo?.playbackWindowInactive(exitSelection.value,returning:previous == .background)
            } else if phase == .background {
                if library.privacy.enabled { invalidate() }
                library.activeVideo?.playbackWindowStopped(exitSelection.value)
            }
        }
    }
    private func waitForLandscape(_ scene:UIWindowScene) -> Bool {
        let direction = PhoneExpansion.request(phoneDirection,
            phone:scene.traitCollection.userInterfaceIdiom == .phone,portraitAction:false)
        return MiniFullscreenRotationPolicy.shouldWait(expanding:customSurface,request:direction,
            portrait:scene.effectiveGeometry.interfaceOrientation.isPortrait,
            window:scene.coordinateSpace.bounds.size,screen:scene.screen.bounds.size)
    }
    private func cancelRotation() {
        let pending = rotation
        rotation = nil
        pending?.cancel()
    }
    private func returnToVideo(_ mini:MiniSession,full:Bool) {
        guard owns(mini),phase == .active,!library.showLogin,library.resumedVideo == nil,mini.current(library),!mini.engine.inPictureInPicture,
              !mini.engine.requestingPicture,let item = mini.engine.source else { return }
        if let rotation {
            if full,rotation.session == mini.id { return }
            cancelRotation()
        }
        guard full,phase == .active,let scene = mini.engine.miniPlaybackScene,
              scene.activationState == .foregroundActive,waitForLandscape(scene),
              let asset = mini.engine.player.currentItem else {
            presentVideo(mini,media:item,full:full,rotation:nil)
            return
        }
        let pending = MiniFullscreenRotation(mini,key:item.key,scene:scene,item:asset)
        rotation = pending
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { [weak pending] _ in
            guard let pending else { return }
            pending.denied()
            finishRotation(pending)
        }
    }
    private func finishRotation(_ pending:MiniFullscreenRotation) {
        guard rotation === pending else { return }
        guard phase == .active,!library.showLogin,library.resumedVideo == nil,let mini = library.mini,owns(mini),
              mini.id == pending.session,mini.current(library),let scene = pending.scene,
              scene.activationState == .foregroundActive,scene === mini.engine.miniPlaybackScene,
              !mini.engine.inPictureInPicture,!mini.engine.requestingPicture,
              mini.engine.player === pending.player,let asset = pending.item,
              mini.engine.player.currentItem === asset,let media = mini.engine.source,
              media.key == pending.key else { cancelRotation(); return }
        rotation = nil
        guard customSurface,PhoneExpansion.request(phoneDirection,phone:true,portraitAction:false) == .horizontal else {
            pending.cancel()
            presentVideo(mini,media:media,full:true,rotation:nil)
            return
        }
        presentVideo(mini,media:media,full:true,rotation:pending)
    }
    private func presentVideo(_ mini:MiniSession,media:Media,full:Bool,rotation:MiniFullscreenRotation?) {
        let destination = MiniResume(session:mini,media:media,expanded:full,rotation:rotation)
        guard mini.engine.seat.take(mini.id,detail:destination.id) else { rotation?.cancel(); return }
        library.mini = nil
        library.resumedVideo = destination
    }
    private func invalidate() {
        if library.privacy.locked,let active = library.activeVideo,
           active.inPictureInPicture || active.requestingPicture { active.stop() }
        if let current = library.mini { library.closeMini(current) }
        if let destination = library.resumedVideo {
            if destination.session.engine.seat.detail == destination.id { destination.session.engine.stop() }
            library.resumedVideo = nil
        }
    }
}

// Attach only an output. No new asset, player, time observer or seek on handoff.
private struct MiniOutput:UIViewControllerRepresentable {
    let engine:Transport
    let player:AVPlayer
    private var exitSelection = PlaybackExitSelection()
    init(engine:Transport,player:AVPlayer) {
        self.engine = engine
        self.player = player
    }
    func makeCoordinator() -> NativePlayer.Coordinator { NativePlayer.Coordinator(engine) }
    func makeUIViewController(context:Context) -> AVPlayerViewController {
        let view = AVPlayerViewController()
        view.showsPlaybackControls = false
        view.updatesNowPlayingInfoCenter = false
        view.allowsPictureInPicturePlayback = engine.nativePictureAvailable
        view.canStartPictureInPictureAutomaticallyFromInline = engine.automaticPicture(exitSelection.value)
        view.videoGravity = .resizeAspect
        view.delegate = context.coordinator
        view.player = player
        engine.bindDisplay(view,mini:true)
        return view
    }
    func updateUIViewController(_ view:AVPlayerViewController,context:Context) {
        guard engine.ownsDisplay(view) else { return }
        if !engine.inPictureInPicture { view.allowsPictureInPicturePlayback = engine.nativePictureAvailable }
        view.canStartPictureInPictureAutomaticallyFromInline = engine.automaticPicture(exitSelection.value)
        if view.player !== player { view.player = player }
    }
    static func dismantleUIViewController(_ view:AVPlayerViewController,coordinator:NativePlayer.Coordinator) {
        let engine = coordinator.engine
        engine.unbindDisplay(view)
        if !engine.inPictureInPicture {
            view.delegate = nil
            view.player = nil
        }
    }
}

// Use one recognizer so a second pointer cancels docking and the final
// remaining pointer cannot fall through as a tap or a new drag.
@MainActor private final class MiniContacts:UIGestureRecognizer {
    var limits:ClosedRange<Double> = 1...1
    private var fingers = Set<UITouch>()
    private(set) var motion = MiniMotion()

    private func sample() {
        if fingers.count >= 2 {
            let pair = fingers.prefix(2).map { $0.location(in:nil) }
            let gap = hypot(pair[0].x - pair[1].x,pair[0].y - pair[1].y)
            motion.pinch(fingers.count == 2 ? Double(gap) : 0,limits:limits)
        } else if let touch = fingers.first,!motion.resizing {
            let point = touch.location(in:nil)
            motion.begin(point,at:touch.timestamp)
            motion.drag(point,at:touch.timestamp)
        }
        if motion.active { state = state == .possible ? .began : .changed }
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        fingers.formUnion(touches)
        sample()
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        sample()
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        if motion.active { sample() }
        fingers.subtract(touches)
        if motion.resizing { motion.releasePair() }
        if fingers.isEmpty { state = motion.active ? .ended : .failed }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        state = motion.active ? .cancelled : .failed
    }
    override func reset() {
        super.reset()
        fingers.removeAll()
        motion = MiniMotion()
    }
}

private struct MiniContactGesture:UIGestureRecognizerRepresentable {
    let limits:ClosedRange<Double>
    let action:(MiniMotion,UIGestureRecognizer.State) -> Void

    func makeUIGestureRecognizer(context:Context) -> MiniContacts {
        let recognizer = MiniContacts(target:nil,action:nil)
        recognizer.limits = limits
        recognizer.cancelsTouchesInView = true
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer:MiniContacts,context:Context) {
        recognizer.limits = limits
    }
    func handleUIGestureRecognizerAction(_ recognizer:MiniContacts,context:Context) {
        action(recognizer.motion,recognizer.state)
    }
}

// Keep MiniOutput mounted while both layers follow the same edge progress.
// The release spring still operates on the card's unscaled window position.
private struct MiniEdgeStage:ViewModifier,Animatable {
    let box:MiniLayout
    let side:MiniLayout.Side
    let origin:CGPoint
    let handleY:Double
    let grip:Bool
    var animatableData:Double
    func body(content:Content) -> some View {
        let frame = box.collapse(animatableData,side:side,from:origin,handleY:handleY)
        let alpha = grip ? frame.gripAlpha : frame.cardAlpha
        return content
            .scaleEffect(x:grip ? 1 : frame.sx,y:grip ? 1 : frame.sy,anchor:.topLeading)
            .opacity(alpha)
            .offset(frame.offset)
            .allowsHitTesting(alpha > 0.01)
    }
}

private struct MiniOverlay:View {
    let session:MiniSession
    let host:UUID
    let restore:(Bool) -> Void
    @Environment(Library.self) private var library
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("playerControlsTimeout") private var timeout = 0
    @Environment(\.displayScale) private var displayScale
    @State private var anchor:CGPoint?
    @State private var landing:MiniLayout.Release?
    @State private var tuckedY:Double?
    @GestureState private var pulling = false
    @State private var handleDrag = MiniHandlePull()
    @State private var lastSide:MiniLayout.Side = .right
    @State private var preferredWidth:Double?
    @State private var stash:MiniLayout.Side?
    @State private var armed:MiniLayout.Side?
    @State private var visible = true
    @State private var revision = 0
    @State private var motion = MiniMotion()
    private var engine:Transport { session.engine }
    private var moving:Bool { motion.active }
    private var chrome:Bool { visible || voiceOver || engine.error != nil }
    private var canSeek:Bool { engine.ready && !engine.live && engine.duration > 0 }
    private var delay:Int? {
        PlayerSurfacePolicy.hideDelay(timeout,playing:engine.playing && !engine.buffering,
            accessible:voiceOver,active:phase == .active && !moving && stash == nil && visible)
    }
    private var aspect:Double {
        let size = engine.player.currentItem?.presentationSize ?? .zero
        guard size.height > 0,size.width > 0 else { return engine.verticalVideo ? 9.0 / 16 : 16.0 / 9 }
        return Double(size.width / size.height)
    }
    private func reveal() { visible = true; revision &+= 1 }
    private func action(_ task:() -> Void) {
        guard phase == .active,!moving,!engine.inPictureInPicture,!engine.requestingPicture,
              !library.showLogin,library.sleepFinished == nil,library.miniWindows.owns(host,session:session.id),
              session.current(library) else { return }
        reveal()
        task()
    }
    private func skip(_ seconds:Double) {
        if canSeek { engine.seek(min(engine.duration,max(0,engine.clock + seconds))) }
    }
    private func icon(_ symbol:String,_ title:String,_ id:String,_ task:@escaping () -> Void) -> some View {
        Button { action(task) } label: {
            Image(systemName:symbol).font(.system(size:16,weight:.semibold))
                .frame(width:46,height:46).contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityIdentifier("mini-" + id)
    }
    private var playButton:some View {
        icon(engine.toggleWillPause ? "pause.fill" : "play.fill",engine.toggleWillPause ? "暂停" : "播放","play") {
            engine.toggle()
        }.disabled(!engine.ready || engine.error != nil)
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(engine.miniProof)
            #endif
    }
    private func tuck(_ side:MiniLayout.Side,box:MiniLayout,position:CGPoint) {
        landing = nil
        anchor = box.clamp(position)
        handleDrag = MiniHandlePull()
        tuckedY = box.handleOrigin(position)
        lastSide = side
        stash = side
    }
    private func menu(_ box:MiniLayout) -> some View {
        Menu {
            Button { action { restore(false) } } label: { Label("返回播放详情",systemImage:"pip.exit") }
                .accessibilityIdentifier("mini-detail")
            Button { action { restore(true) } } label: { Label("展开到全屏",systemImage:"arrow.up.left.and.arrow.down.right") }
            if engine.supportsMini,let target = MiniListenTarget(session:session.id,scope:session.scope,
                item:engine.source,cached:engine.offline,online:engine.onlineRequested) {
                Button {
                    action { library.listenFromMini(session,host:host,expected:target) }
                } label: {
                    Label("切换到听视频",systemImage:"headphones")
                }
                .accessibilityIdentifier("mini-listen")
            }
            Button(engine.toggleWillPause ? "暂停" : "播放") { action { engine.toggle() } }.disabled(!engine.ready)
            if canSeek {
                Button("快退 10 秒") { action { skip(-10) } }
                Button("快进 10 秒") { action { skip(10) } }
            }
            if engine.canRequestPicture {
                Button { action { engine.requestPicture() } } label: { Label("桌面画中画",systemImage:"pip.enter") }
            }
            Button("恢复默认大小") {
                action {
                    guard stash == nil else { return }
                    landing = nil
                    anchor = box.resetAnchor(anchor)
                    preferredWidth = nil
                }
            }.accessibilityIdentifier("mini-reset-size")
            Button("收起到屏幕边缘") {
                action {
                    let point = box.clamp(anchor)
                    tuck(box.nearest(point),box:box,position:point)
                }
            }.accessibilityIdentifier("mini-stash")
            Button("关闭小窗",role:.destructive) { action { library.closeMini(session) } }
        } label: {
            Image(systemName:"ellipsis").font(.headline).frame(width:46,height:46).contentShape(Rectangle())
        }.accessibilityLabel("小窗操作").accessibilityIdentifier("mini-menu")
    }
    private func controls(_ layout:MiniLayout) -> some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                if layout.close {
                    icon("xmark","关闭小窗","close") { library.closeMini(session) }
                }
                Spacer(minLength:0)
                if layout.headerPlay,!moving { playButton }
                menu(layout)
                if layout.expand {
                    icon("arrow.up.left.and.arrow.down.right","展开到全屏","expand") { restore(true) }
                }
            }
            Spacer(minLength:0)
            if layout.bottom,!moving {
                HStack(spacing:4) {
                    if layout.seek,canSeek { icon("gobackward.10","快退 10 秒","back") { skip(-10) } }
                    playButton
                    if layout.seek,canSeek { icon("goforward.10","快进 10 秒","forward") { skip(10) } }
                }
            }
        }
        .buttonStyle(.plain).foregroundStyle(.white).shadow(color:.black,radius:3)
        .background {
            LinearGradient(colors:[.black.opacity(0.68),.clear,.black.opacity(0.62)],
                           startPoint:.top,endPoint:.bottom).allowsHitTesting(false)
        }
    }
    private func move(_ update:MiniMotion,state:UIGestureRecognizer.State,screen:CGSize,
                      base:MiniLayout,start:CGPoint,nominal:Double) {
        guard stash == nil,session.current(library),!engine.inPictureInPicture,phase == .active,
              state == .began || state == .changed || state == .ended else {
            motion = MiniMotion()
            armed = nil
            return
        }
        let point = CGPoint(x:start.x + update.offset.width,y:start.y + update.offset.height)
        let side = update.resizing ? nil : base.stash(point.x,previous:armed)
        guard state == .ended else {
            landing = nil
            motion = update
            armed = side
            return
        }
        armed = nil
        reveal()
        if update.resizing {
            let next = min(base.maxWidth,max(base.minWidth,nominal * update.zoom))
            preferredWidth = next
            anchor = MiniLayout(screen:screen,aspect:aspect,requested:next).clamp(point)
            motion = MiniMotion()
        } else {
            let drop = base.release(point,velocity:update.velocity,scale:Double(displayScale),armed:side)
            motion = MiniMotion()
            if let edge = drop.stash {
                if side == nil { UIImpactFeedbackGenerator(style:.light).impactOccurred() }
                tuck(edge,box:base,position:drop.target)
            } else {
                landing = drop
                anchor = drop.target
            }
        }
    }
    private func spring(_ speed:CGFloat,at point:CGPoint) -> Animation? {
        guard !reduceMotion,!moving,stash == nil,landing?.target == point else { return nil }
        return .interpolatingSpring(mass:1,stiffness:1500,damping:77.46,initialVelocity:Double(speed))
    }
    private func card(_ box:MiniLayout) -> some View {
        ZStack {
            MiniOutput(engine:engine,player:engine.player)
                .allowsHitTesting(false).accessibilityHidden(true)
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count:2) { action { restore(true) } }
                .onTapGesture {
                    guard !moving,session.current(library) else { return }
                    visible.toggle()
                    revision &+= 1
                }
                .accessibilityHidden(true)
            if engine.error != nil {
                Button(engine.canRetryPlayback ? "返回详情重试" : "返回详情") { action { restore(false) } }.font(.caption)
                    .foregroundStyle(.white).buttonStyle(.bordered)
            } else if engine.requestingPicture || engine.buffering || engine.busy { ProgressView().tint(.white).allowsHitTesting(false) }
            if let pending = engine.picturePreparation,pending.stage != .submitted {
                Button("取消画中画") { engine.cancelPreparingPicture(pending.id) }
                    .font(.caption.bold()).buttonStyle(.borderedProminent)
                    .accessibilityHint(Text(pending.stage.label))
                    .accessibilityIdentifier("mini-pip-cancel")
            } else if chrome || moving { controls(box) }
        }
        .background(.black)
        .overlay(alignment:.bottom) {
            if canSeek {
                GeometryReader { geo in
                    Rectangle().fill(Color.accentColor)
                        .frame(width:geo.size.width * min(1,max(0,engine.clock / engine.duration)))
                }.frame(height:2).background(.white.opacity(0.24)).opacity(chrome && !moving ? 1 : 0.46)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(.rect(cornerRadius:box.radius))
        .overlay { RoundedRectangle(cornerRadius:box.radius).stroke(.white.opacity(0.25),lineWidth:0.5).allowsHitTesting(false) }
        .shadow(color:.black.opacity(0.34),radius:12,y:4)
        .frame(width:box.width,height:box.height)
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("mini-card")
    }
    private func grip(_ side:MiniLayout.Side,_ box:MiniLayout,highlighted:Bool) -> some View {
        let left = side == .left
        return Image(systemName:left ? "chevron.right" : "chevron.left")
            .font(.system(size:13,weight:.semibold))
            .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
            .offset(x:left ? 3 : -3)
            .frame(width:24,height:48)
            .background(.regularMaterial,in:.rect(cornerRadius:14))
            .overlay {
                RoundedRectangle(cornerRadius:14)
                    .stroke(.primary.opacity(highlighted ? 0.28 : 0.14),lineWidth:0.8)
            }
            .shadow(color:.black.opacity(0.22),radius:3)
            .offset(x:left ? -8 : 8)
            .frame(width:box.handleWidth,height:box.handleHeight,alignment:left ? .leading : .trailing)
            .contentShape(Rectangle())
    }
    private func untuck(_ side:MiniLayout.Side,_ box:MiniLayout,y:Double) {
        guard stash == side,phase == .active,!engine.inPictureInPicture,session.current(library) else { return }
        anchor = box.restore(side,handleY:y)
        tuckedY = y
        stash = nil
        UIImpactFeedbackGenerator(style:.light).impactOccurred()
        reveal()
    }
    private func handle(_ side:MiniLayout.Side,_ box:MiniLayout,y:Double) -> some View {
        func track(_ translation:CGSize) {
            guard stash == side,phase == .active,!engine.inPictureInPicture,session.current(library) else { return }
            handleDrag.update(translation,side:side,box:box,origin:y)
            let moved = box.clampedHandle(handleDrag.y ?? y)
            if handleDrag.restored { untuck(side,box,y:moved) }
            else { tuckedY = moved }
        }
        let drag = DragGesture(minimumDistance:6,coordinateSpace:.global)
            .updating($pulling) { _,state,_ in state = true }
            .onChanged { track($0.translation) }
            .onEnded { value in
                track(value.translation)
                handleDrag = MiniHandlePull()
            }
        return Button { untuck(side,box,y:y) } label: {
            grip(side,box,highlighted:false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示小窗").accessibilityIdentifier("mini-show")
        .accessibilityHint("轻点或向屏幕内拖动以展开，上下拖动可调整位置")
        .highPriorityGesture(drag)
    }
    private var edgeAnimation:Animation? {
        reduceMotion || engine.inPictureInPicture ? nil : .timingCurve(0.4,0,0.2,1,duration:0.22)
    }
    var body:some View {
        GeometryReader { geo in
            let base = MiniLayout(screen:geo.size,aspect:aspect,requested:preferredWidth)
            let nominal = min(base.maxWidth,max(base.minWidth,preferredWidth ?? base.defaultWidth))
            let box = MiniLayout(screen:geo.size,aspect:aspect,requested:nominal * motion.zoom)
            let start = base.clamp(anchor)
            let position = box.clamp(CGPoint(x:start.x + motion.offset.width,y:start.y + motion.offset.height))
            let limits = (base.minWidth / nominal)...(base.maxWidth / nominal)
            let side = stash ?? lastSide
            let gripY = box.clampedHandle(tuckedY ?? box.handleOrigin(position))
            let progress = stash == nil ? 0.0 : 1.0
            ZStack(alignment:.topLeading) {
                card(box)
                    .gesture(MiniContactGesture(limits:limits) { value,state in
                        move(value,state:state,screen:geo.size,base:base,start:start,nominal:nominal)
                    })
                    .modifier(MiniEdgeStage(box:box,side:side,origin:position,handleY:gripY,
                                            grip:false,animatableData:progress))
                    .animation(edgeAnimation,value:stash)
                    .offset(x:position.x)
                    .animation(spring(landing?.initial.width ?? 0,at:position),value:position.x)
                    .offset(y:position.y)
                    .animation(spring(landing?.initial.height ?? 0,at:position),value:position.y)
                    .opacity(engine.inPictureInPicture ? 0 : 1)
                    .allowsHitTesting(stash == nil && !engine.inPictureInPicture)
                    .accessibilityHidden(stash != nil || engine.inPictureInPicture)
                handle(side,box,y:gripY)
                    .modifier(MiniEdgeStage(box:box,side:side,origin:position,handleY:gripY,
                                            grip:true,animatableData:progress))
                    .animation(edgeAnimation,value:stash)
                    .offset(x:position.x,y:position.y)
                    .opacity(engine.inPictureInPicture ? 0 : 1)
                    .allowsHitTesting(stash != nil && !engine.inPictureInPicture)
                    .accessibilityHidden(stash == nil || engine.inPictureInPicture)
                if stash == nil,moving,!motion.resizing,!engine.inPictureInPicture,
                   let preview = box.preview(Double(start.x + motion.offset.width)) {
                    grip(preview.side,box,highlighted:armed == preview.side)
                        .overlay(alignment:.leading) {
                            if armed == preview.side {
                                Text("松手收起").font(.caption).lineLimit(1).foregroundStyle(.white)
                                    .padding(.vertical,8).frame(width:88)
                                    .background(.black.opacity(0.78),in:.rect(cornerRadius:12))
                                    .offset(x:preview.side == .left ? 48 : -96)
                            }
                        }
                        .opacity(0.3 + 0.7 * preview.progress)
                        .scaleEffect(0.88 + 0.12 * preview.progress,anchor:preview.side == .left ? .leading : .trailing)
                        .offset(x:preview.side == .left ? 0 : geo.size.width - box.handleWidth,
                                y:box.handleOrigin(position))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .onChange(of:pulling) { if !pulling { handleDrag = MiniHandlePull() } }
        }
        .alert("画中画",isPresented:Binding(get:{ engine.pictureFailure != nil },set:{ if !$0 { engine.pictureFailure = nil } })) {
            Button("好") { engine.pictureFailure = nil }
        } message: { Text(engine.pictureFailure ?? "") }
        .onChange(of:engine.playing) { reveal() }
        .onChange(of:engine.inPictureInPicture) {
            motion = MiniMotion()
            handleDrag = MiniHandlePull()
            reveal()
        }
        .onChange(of:phase) {
            if phase != .active {
                motion = MiniMotion()
                handleDrag = MiniHandlePull()
            }
        }
        .onChange(of:moving) { if !moving { armed = nil } }
        .onChange(of:armed) {
            if armed != nil { UIImpactFeedbackGenerator(style:.light).impactOccurred() }
        }
        .task(id:"\(revision)-\(delay ?? -1)") {
            guard let delay else { return }
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            if !Task.isCancelled { visible = false }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
// A simulator calls the production AVKit delegates on a real push and pop.
// This validates the app's replies, not the availability of system PiP.
struct PictureRestoreCheck:View {
    @Environment(Library.self) private var library
    @State private var open = false
    @State private var started = false
    var body:some View {
        NavigationStack {
            Text("画中画还原回调检查")
                .navigationDestination(isPresented:$open) {
                    DetailPlayer(item:SampleTransfer.sample,jump:6,firstPlay:false)
                }
        }
        .onChange(of:library.ready,initial:true) {
            guard library.ready,!started else { return }
            started = true
            Task { @MainActor in
                do {
                    guard library.account == nil,library.stored.contains(where:{ $0.id == SampleTransfer.sample.key }) else {
                        throw Failure("需要访客离线双轨样本")
                    }
                    open = true
                    for _ in 0..<120 {
                        if library.activeVideo?.firstFrame == true { break }
                        try await Task.sleep(for:.milliseconds(120))
                    }
                    guard let engine = library.activeVideo else { throw Failure("没有详情播放器") }
                    let result = try await engine.exercisePictureCallbacks(library) { open = false }
                    PlaybackCheck.report(result,name:"picture")
                } catch {
                    PlaybackCheck.report("Picture failed \(error.localizedDescription)",name:"picture")
                }
            }
        }
    }
}

struct MiniPlayerPreview:View {
    @Environment(Library.self) private var library
    @State private var open = false
    var body:some View {
        NavigationStack {
            if library.ready,let copy = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }) {
                Button { open = true } label: {
                    Label("打开离线双轨样本",systemImage:"play.rectangle")
                }.accessibilityIdentifier("mini-source")
                    .navigationTitle("小窗播放")
                    .navigationDestination(isPresented:$open) {
                        DetailPlayer(item:copy.item,jump:3,firstPlay:false)
                    }
            } else { Text("等待上游双轨样本") }
        }
    }
}
#endif
