// GPL-3.0 · AudioNowPlayingBar, AppNavigationBottomChrome and AudioNowPlayingSession.
import SwiftUI

// A route with a fixed composer must not lose its bottom buttons to
// either the expanded bar or the floating cover. Scope this to the tab
// hierarchy instead of keeping a mutable flag in a shared player.
private struct AudioBarConflict:PreferenceKey {
    static var defaultValue:Bool { false }
    static func reduce(value:inout Bool,nextValue:()->Bool) { value = value || nextValue() }
}
private struct AudioBarObstacle:ViewModifier {
    @State private var visible = false
    func body(content:Content) -> some View {
        content.preference(key:AudioBarConflict.self,value:visible)
            .onAppear { visible = true }.onDisappear { visible = false }
    }
}
extension View {
    func avoidAudioBar() -> some View { modifier(AudioBarObstacle()) }
}
private struct AudioBarClearance:EnvironmentKey {
    static let defaultValue:CGFloat = 0
}
private struct ListenVideoActionKey:EnvironmentKey {
    static let defaultValue:(@MainActor (AudioBarPolicy.ListenerVisit) -> Void)? = nil
}
extension EnvironmentValues {
    var audioBarClearance:CGFloat {
        get { self[AudioBarClearance.self] }
        set { self[AudioBarClearance.self] = newValue }
    }
    fileprivate var listenVideoAction:(@MainActor (AudioBarPolicy.ListenerVisit) -> Void)? {
        get { self[ListenVideoActionKey.self] }
        set { self[ListenVideoActionKey.self] = newValue }
    }
}

struct AudioBarSettings:View {
    @AppStorage(AudioBarPolicy.enabledKey) private var enabled = true
    @AppStorage(AudioBarPolicy.opensAudioKey) private var opensAudio = false
    @AppStorage(AudioBarPolicy.closeKey) private var closeButton = true
    var body:some View {
        Toggle("底部听视频条",isOn:$enabled)
            .accessibilityIdentifier("audio-bar-enabled")
        if enabled {
            Picker("退出视频后轻点标题打开",selection:$opensAudio) {
                Text("视频详情").tag(false)
                Text("听视频").tag(true)
            }
            Text("从听视频页最小化后，轻点播放条会回到听视频，切歌后也一样。")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("显示播放条关闭按钮",isOn:$closeButton)
            Text("在展开的播放条上向上或向下滑动可收起。拖动封面球调整高度或换边，轻点还原。收听队列时左右滑动可切换曲目。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// Route through the hosting scene. A second window must not independently
// present a copy of the same video or pause another scene's new listener.
struct ListenModeActions:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.listenVideoAction) private var openVideo
    @AppStorage(AudioBarPolicy.enabledKey) private var enabled = true
    @AppStorage("privateMode") private var privateMode = false
    var body:some View {
        if !privateMode,let visit = library.listenReturnVisit {
            Section {
                HStack(spacing:18) {
                    Button {
                        guard phase == .active else { return }
                        library.minimizeListener(visit)
                    } label: {
                        Label(enabled ? "最小化到播放条" : "开启播放条并最小化",systemImage:"chevron.down")
                    }
                    .accessibilityIdentifier("listen-minimize")
                    Spacer(minLength:0)
                    if let openVideo {
                        Button {
                            guard phase == .active else { return }
                            openVideo(visit)
                        } label: {
                            Label("切回视频",systemImage:"play.rectangle")
                        }
                        .accessibilityHint("从当前曲目和播放位置打开视频")
                        .accessibilityIdentifier("listen-return-video")
                    }
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
                .frame(minHeight:44)
            }
        }
    }
}

struct AudioBarHost:ViewModifier {
    private struct Destination:Identifiable {
        let id = UUID()
        let scope:HistoryScope
        let point:AudioBarPolicy.Moment
    }
    @Environment(Library.self) private var library
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var phase
    @AppStorage(AudioBarPolicy.enabledKey) private var enabled = true
    @AppStorage(AudioBarPolicy.opensAudioKey) private var opensAudio = false
    @AppStorage("privateMode") private var privacy = false
    @State private var destination:Destination?
    @State private var dock = AudioBarPolicy.Dock()
    @State private var conflict = false
    @State private var keyboard = false

    private var session:AudioBarPolicy.Session? {
        guard let value = library.audioBarSession,phase == .active,!privacy,
              AudioBarPolicy.visible(enabled:enabled,active:library.canShowAudioBar(value),
                listenerPage:library.tab == 3,window:library.mini != nil || library.pictureOwner != nil,
                otherPlayer:library.activeVideo != nil || library.resumedVideo != nil || destination != nil,
                landscape:vertical == .compact,tablet:UIDevice.current.userInterfaceIdiom == .pad,
                conflict:conflict || keyboard || library.showLogin || library.sleepFinished != nil),
              value.bookmark != nil || library.listener.audioBarMedia != nil else { return nil }
        return value
    }
    private func expand(_ value:AudioBarPolicy.Session) {
        guard let current = session,current.id == value.id,library.canUseAudioBar(current),
              let point = current.bookmark ?? library.listener.audioBarPoint else { return }
        if AudioBarPolicy.destination(setting:opensAudio,origin:current.origin,bvid:point.item.bv) == .audio {
            library.enterAudioBar(current,play:false)
        } else {
            // Returning to video is independent of the autoplay preference.
            // An idle bookmark stays paused; a live listener hands off its
            // current intent to the exact part before the old player stops.
            if current.bookmark == nil { library.listener.pause() }
            destination = Destination(scope:current.scope,point:point)
        }
    }
    private func openCurrentVideo(_ visit:AudioBarPolicy.ListenerVisit) {
        guard phase == .active,!privacy,destination == nil,
              let point = library.takeListenVideo(visit) else { return }
        destination = Destination(scope:visit.scope,point:point)
    }
    func body(content:Content) -> some View {
        let current = session
        let bar = current != nil && dock.side == nil
        let bubble = current != nil && dock.side != nil
        let reserve = AudioBarPolicy.clearance(independent:bubble,nativeBar:bar,base:0,existing:0)
        return content
            .environment(\.audioBarClearance,reserve)
            .environment(\.listenVideoAction,openCurrentVideo)
            .onPreferenceChange(AudioBarConflict.self) { conflict = $0 }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in
                keyboard = true
            }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in
                keyboard = false
            }
            .tabViewBottomAccessory(isEnabled:bar) {
                if let current,bar {
                    AudioBarRow(session:current,expand:{ expand(current) },collapse:{
                        guard session?.id == current.id,dock.side == nil else { return }
                        dock.collapse()
                    }).id(current.id)
                }
            }
            .overlay {
                if let current,bubble {
                    AudioEdgeBall(session:current,dock:$dock).id(current.id)
                }
            }
            .onChange(of:library.audioBarSession?.id) {
                if library.audioBarSession == nil { dock = AudioBarPolicy.Dock() }
            }
            .onChange(of:library.tab) { if library.tab == 3 { dock.restore() } }
            .fullScreenCover(item:$destination) { target in
                NavigationStack {
                    if target.scope.accepts(library.historyScope,loggedIn:library.account?.id),
                       !library.privacy.locked,!privacy {
                        DetailPlayer(item:target.point.item,jump:target.point.position,exactEntry:true,
                                     firstPlay:target.point.playing,onlineEntry:target.point.online,finishRestore:{
                            if destination?.id == target.id { destination = nil }
                        })
                    }
                }.overlay { SleepFinishedPrompt() }
            }
            .onChange(of:library.historyScope) {
                destination = nil
                dock = AudioBarPolicy.Dock()
            }
            .onChange(of:library.privacy.locked) {
                if library.privacy.locked { library.clearAudioBar(); destination = nil }
            }
            .onChange(of:privacy) {
                library.clearAudioBar()
                if privacy { destination = nil }
            }
            .onChange(of:enabled) { if !enabled { library.clearAudioBar() } }
    }
}

private struct AudioEdgeBall:View {
    let session:AudioBarPolicy.Session
    @Binding var dock:AudioBarPolicy.Dock
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @GestureState private var drag = AudioBarPolicy.Dock.Drag()
    private var active:Bool {
        phase == .active && dock.side != nil && library.canUseAudioBar(session)
    }
    private func gesture(_ box:AudioBarPolicy.Dock.Box) -> some Gesture {
        DragGesture(minimumDistance:6,coordinateSpace:.global)
            .updating($drag) { value,state,transaction in
                transaction.animation = nil
                state.update(value.translation,origin:dock.lift,in:box)
            }
            .onEnded { value in
                guard active else { return }
                var end = drag
                end.update(value.translation,origin:dock.lift,in:box)
                var next = dock
                end.finish(&next,in:box)
                withAnimation(reduce || steady ? nil : .easeOut(duration:0.18)) { dock = next }
            }
    }
    private func move(_ side:AudioBarPolicy.Dock.Side,by amount:CGFloat,in box:AudioBarPolicy.Dock.Box) {
        guard active else { return }
        dock.place(side,height:box.clamp(dock.lift)+amount,in:box)
    }
    var body:some View {
        if let item = session.bookmark?.item ?? library.listener.audioBarMedia,let side = dock.side {
            let playing = session.bookmark?.playing ?? library.listener.toggleWillPause
            GeometryReader { proxy in
                let safe = proxy.safeAreaInsets
                let box = AudioBarPolicy.Dock.Box(size:proxy.size,top:safe.top,bottomInset:safe.bottom,
                    leading:safe.leading,trailing:safe.trailing,
                    tablet:UIDevice.current.userInterfaceIdiom == .pad && horizontal == .regular)
                let center = drag.point(dock,in:box)
                // Lay out only a 48-point button at its painted center.
                // No transparent full-width hit target or stationary blur.
                Button {
                    if active { dock.restore() }
                } label: {
                    Cover(item.cover,symbol:"music.note")
                        .frame(width:48,height:48).background(Color.secondary.opacity(0.2))
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(Color.accentColor.opacity(playing ? 0.75 : 0.35),lineWidth:1.5) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).contentShape(Circle())
                .shadow(color:.black.opacity(0.23),radius:6,y:2)
                .highPriorityGesture(gesture(box))
                .accessibilityLabel("展开听视频条，" + item.title)
                .accessibilityValue(playing ? "正在收听" : "已暂停")
                .accessibilityIdentifier("audio-bar-edge")
                .accessibilityAction(named:"移到另一侧") { move(side == .right ? .left : .right,by:0,in:box) }
                .accessibilityAction(named:"上移") { move(side,by:64,in:box) }
                .accessibilityAction(named:"下移") { move(side,by:-64,in:box) }
                .position(center)
                .id(box)
            }
        }
    }
}

private struct AudioBarTitle:View {
    let session:AudioBarPolicy.Session
    let inline:Bool
    let open:() -> Void
    @Environment(Library.self) private var library
    var body:some View {
        if let point = session.bookmark ?? library.listener.audioBarPoint {
            Button(action:open) {
                HStack(spacing:8) {
                    Cover(point.item.cover).frame(width:34,height:34).clipShape(.rect(cornerRadius:8))
                    if !inline {
                        VStack(alignment:.leading,spacing:2) {
                            Text(point.item.title).font(.subheadline.weight(.medium))
                            Text((point.playing ? "正在收听" : "已暂停") + " · " + Format.clock(point.position))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }
            .accessibilityLabel(point.item.title + "，" + Format.clock(point.position))
            .accessibilityIdentifier("audio-bar-open")
        }
    }
}

private struct AudioBarRow:View {
    let session:AudioBarPolicy.Session
    let expand,collapse:() -> Void
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @GestureState private var swipe = AudioBarPolicy.Swipe()
    @State private var barWidth:CGFloat = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage(AudioBarPolicy.closeKey) private var closeButton = true
    private var active:Bool { phase == .active && library.canUseAudioBar(session) }
    private var inline:Bool { placement == .inline }
    private func dismiss() {
        if active { library.dismissAudioBar(session) }
    }
    private var swipeGesture:some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($swipe) { value,state,transaction in
                transaction.animation = nil
                state.update(value.translation,independent:!inline)
            }
            .onEnded { value in
                guard active else { return }
                var end = swipe
                end.update(value.translation,independent:!inline)
                switch end.action {
                case .collapse: if !inline { collapse() }
                case .skip(let direction):
                    guard session.bookmark == nil,library.canStepListen(direction) else { return }
                    library.next(direction)
                case .none: break
                }
            }
    }
    @ViewBuilder private func skip(_ offset:Int) -> some View {
        Button {
            guard active,session.bookmark == nil else { return }
            library.next(offset)
        } label: {
            Image(systemName:offset < 0 ? "backward.end.fill" : "forward.end.fill")
                .frame(width:36,height:40)
        }.accessibilityLabel(offset < 0 ? "上一首" : "下一首")
            .disabled(!library.canStepListen(offset))
    }
    var body:some View {
        if library.canShowAudioBar(session) {
            let playing = session.bookmark?.playing ?? library.listener.toggleWillPause
            HStack(spacing:2) {
                AudioBarTitle(session:session,inline:inline) { if active { expand() } }
                if !inline,session.bookmark == nil { skip(-1) }
                Button {
                    guard active else { return }
                    if session.bookmark != nil { library.enterAudioBar(session,play:true) }
                    else { library.listener.toggle() }
                } label: {
                    Image(systemName:playing ? "pause.fill" : "play.fill").frame(width:40,height:40)
                }
                .accessibilityLabel(playing ? "暂停" : "继续收听")
                .accessibilityIdentifier("audio-bar-toggle")
                if !inline,session.bookmark == nil { skip(1) }
                if !inline,closeButton {
                    Button(action:dismiss) { Image(systemName:"xmark").frame(width:36,height:40) }
                        .accessibilityLabel("暂停并关闭播放条")
                        .accessibilityIdentifier("audio-bar-close")
                }
            }
            .padding(.horizontal,10).buttonStyle(.plain)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            .contentShape(Rectangle())
            .offset(reduce || steady ? .zero : swipe.offset(width:barWidth))
            .animation(reduce || steady ? nil : .easeOut(duration:0.18),value:swipe.axis == .waiting)
            .highPriorityGesture(swipeGesture)
            .contextMenu {
                if !inline { Button("收起到屏幕边缘",systemImage:"arrow.down.right",action:collapse) }
                Button("暂停并关闭播放条",systemImage:"xmark",action:dismiss)
            }
        }
    }
}
