// GPL-3.0 · MiniPlayerManager, MiniPlayerOverlay, PlayerPipEntryAction.
import SwiftUI
import AVKit

struct MiniSession:Identifiable {
    let id = UUID()
    let engine:Transport
    let scope:HistoryScope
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
}

struct MiniPlaybackSettings:View {
    @AppStorage("miniPlayerMode") private var mode = 0
    @AppStorage("stopPlaybackOnExit") private var stop = false
    @AppStorage("backgroundPlaybackEnabled") private var background = true
    var body:some View {
        Section {
            Picker("小窗播放模式",selection:$mode) {
                ForEach(MiniPlayerMode.allCases,id:\.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            Toggle("允许后台播放",isOn:$background)
            Toggle("离开时停止播放",isOn:$stop)
        } footer: {
            Text("默认返回时停止。开启应用内小窗后，点返回可保留当前视频。桌面画中画还需系统允许。关闭后台播放或选择离开时停止会停用自动进入，仍可手动打开小窗。")
        }
    }
}

struct MiniPlayerHost:ViewModifier {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("backgroundPlaybackEnabled") private var background = true
    @AppStorage("stopPlaybackOnExit") private var stop = false
    func body(content:Content) -> some View {
        @Bindable var model = library
        return content.overlay {
            if let mini = library.mini,mini.current(library),!library.privacy.enabled || phase == .active {
                MiniOverlay(session:mini) { full in returnToVideo(mini,full:full) }
                    .id(mini.id)
            }
        }
        .fullScreenCover(item:$model.resumedVideo) { destination in
            let session = destination.session
            NavigationStack {
                if session.scope == library.historyScope,!library.privacy.locked {
                    DetailPlayer(item:destination.media,playlist:session.engine.playlist,
                                 watchLater:session.engine.watchLater,resume:destination,finishRestore:{
                        if library.resumedVideo?.id == destination.id { library.resumedVideo = nil }
                    })
                }
            }
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { invalidate() } }
        .onChange(of:library.historyScope) { invalidate() }
        .onChange(of:phase) {
            guard phase == .background else { return }
            if library.privacy.enabled { invalidate() }
            if !background || stop {
                if let video = library.activeVideo,!video.inPictureInPicture,!video.requestingPicture { video.pause() }
            }
        }
    }
    private func returnToVideo(_ mini:MiniSession,full:Bool) {
        guard library.resumedVideo == nil,mini.current(library),!mini.engine.inPictureInPicture,
              let item = mini.engine.source else { return }
        let destination = MiniResume(session:mini,media:item,expanded:full)
        guard mini.engine.seat.take(mini.id,detail:destination.id) else { return }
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
    @AppStorage("miniPlayerMode") private var mode = 0
    @AppStorage("stopPlaybackOnExit") private var stop = false
    @AppStorage("backgroundPlaybackEnabled") private var background = true
    func makeCoordinator() -> NativePlayer.Coordinator { NativePlayer.Coordinator(engine) }
    func makeUIViewController(context:Context) -> AVPlayerViewController {
        let view = AVPlayerViewController()
        view.showsPlaybackControls = false
        view.updatesNowPlayingInfoCenter = false
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        view.delegate = context.coordinator
        view.player = player
        engine.bindDisplay(view,mini:true)
        return view
    }
    func updateUIViewController(_ view:AVPlayerViewController,context:Context) {
        guard engine.ownsDisplay(view) else { return }
        view.canStartPictureInPictureAutomaticallyFromInline = !engine.requestingPicture && (MiniPlayerMode(rawValue:mode) ?? .off)
            .allowsSystem(active:true,stop:stop,background:background)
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

private struct MiniOverlay:View {
    let session:MiniSession
    let restore:(Bool) -> Void
    @Environment(Library.self) private var library
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("playerControlsTimeout") private var timeout = 0
    @State private var anchor:CGPoint?
    @State private var preferredWidth:Double?
    @State private var stash:MiniLayout.Side?
    @State private var armed:MiniLayout.Side?
    @State private var visible = true
    @State private var revision = 0
    @GestureState private var delta = CGSize.zero
    @GestureState private var zoom = 1.0
    private var engine:Transport { session.engine }
    private var moving:Bool { delta != .zero || zoom != 1 }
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
        guard !moving,!engine.inPictureInPicture,session.current(library) else { return }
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
        icon(engine.playing ? "pause.fill" : "play.fill",engine.playing ? "暂停" : "播放","play") {
            engine.toggle()
        }.disabled(!engine.ready || engine.error != nil)
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(engine.miniProof)
            #endif
    }
    private var menu:some View {
        Menu {
            Button { action { restore(false) } } label: { Label("返回播放详情",systemImage:"pip.exit") }
                .accessibilityIdentifier("mini-detail")
            Button { action { restore(true) } } label: { Label("展开到全屏",systemImage:"arrow.up.left.and.arrow.down.right") }
            Button(engine.playing ? "暂停" : "播放") { action { engine.toggle() } }.disabled(!engine.ready)
            if canSeek {
                Button("快退 10 秒") { action { skip(-10) } }
                Button("快进 10 秒") { action { skip(10) } }
            }
            if engine.canRequestPicture {
                Button { action { engine.requestPicture() } } label: { Label("桌面画中画",systemImage:"pip.enter") }
            }
            Button("收起到屏幕边缘") { action { stash = .right } }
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
                menu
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
    private func drag(_ box:MiniLayout,_ start:CGPoint) -> some Gesture {
        DragGesture(minimumDistance:6,coordinateSpace:.global)
            .updating($delta) { value,state,_ in state = value.translation }
            .onChanged { value in
                armed = box.stash(start.x + value.translation.width,previous:armed)
            }
            .onEnded { value in
                guard zoom == 1 else { armed = nil; return }
                let x = start.x + value.translation.width
                anchor = box.clamp(CGPoint(x:x,y:start.y + value.translation.height))
                stash = box.stash(x,previous:armed)
                armed = nil
                reveal()
            }
    }
    private func resize(_ box:MiniLayout,_ start:CGPoint,_ base:Double) -> some Gesture {
        MagnifyGesture()
            .updating($zoom) { value,state,_ in state = Double(value.magnification) }
            .onEnded { value in
                preferredWidth = min(box.maxWidth,max(box.minWidth,base * Double(value.magnification)))
                anchor = start
                armed = nil
                reveal()
            }
    }
    private func card(_ box:MiniLayout) -> some View {
        ZStack {
            MiniOutput(engine:engine,player:engine.player)
                .allowsHitTesting(false).accessibilityHidden(true)
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count:2) { action { restore(true) } }
                .onTapGesture { visible.toggle(); revision &+= 1 }
                .accessibilityHidden(true)
            if engine.error != nil {
                Button("返回详情重试") { action { restore(false) } }.font(.caption)
                    .foregroundStyle(.white).buttonStyle(.bordered)
            } else if engine.requestingPicture || engine.buffering || engine.busy { ProgressView().tint(.white).allowsHitTesting(false) }
            if chrome || moving { controls(box) }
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
    }
    private func handle(_ side:MiniLayout.Side,_ box:MiniLayout,_ width:CGFloat,_ y:CGFloat) -> some View {
        let left = side == .left
        return Button {
            anchor = box.clamp(CGPoint(x:left ? box.minX : box.maxX,y:y))
            stash = nil
            reveal()
        } label: {
            Image(systemName:left ? "chevron.right" : "chevron.left")
                .font(.title3.bold()).frame(width:box.handleWidth,height:box.handleHeight)
                .background(.black.opacity(0.83),in:.rect(cornerRadius:12)).foregroundStyle(.white)
        }.accessibilityLabel("显示小窗").accessibilityIdentifier("mini-show")
            .offset(x:left ? 0 : width - box.handleWidth,y:y)
    }
    var body:some View {
        GeometryReader { geo in
            let base = MiniLayout(screen:geo.size,aspect:aspect,requested:preferredWidth)
            let nominal = min(base.maxWidth,max(base.minWidth,preferredWidth ?? base.defaultWidth))
            let box = MiniLayout(screen:geo.size,aspect:aspect,requested:nominal * zoom)
            let start = base.clamp(anchor)
            let position = box.clamp(CGPoint(x:start.x + delta.width,y:start.y + delta.height))
            ZStack(alignment:.topLeading) {
                card(box)
                    .simultaneousGesture(drag(base,start))
                    .simultaneousGesture(resize(base,start,nominal))
                    .offset(x:position.x,y:position.y)
                    .opacity(stash == nil && !engine.inPictureInPicture ? 1 : 0)
                    .allowsHitTesting(stash == nil && !engine.inPictureInPicture)
                    .accessibilityHidden(stash != nil || engine.inPictureInPicture)
                if let stash,!engine.inPictureInPicture {
                    handle(stash,box,geo.size.width,position.y)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .animation(reduceMotion ? nil : .easeOut(duration:0.18),value:stash)
        }
        .alert("画中画",isPresented:Binding(get:{ engine.pictureFailure != nil },set:{ if !$0 { engine.pictureFailure = nil } })) {
            Button("好") { engine.pictureFailure = nil }
        } message: { Text(engine.pictureFailure ?? "") }
        .onChange(of:engine.playing) { reveal() }
        .onChange(of:engine.inPictureInPicture) { reveal() }
        .onChange(of:moving) { if !moving { armed = nil } }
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
