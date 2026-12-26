// GPL-3.0 · AudioNowPlayingBar, AppNavigationBottomChrome and AudioNowPlayingSession.
import SwiftUI

struct AudioBarSettings:View {
    @AppStorage(AudioBarPolicy.enabledKey) private var enabled = true
    @AppStorage(AudioBarPolicy.opensAudioKey) private var opensAudio = false
    @AppStorage(AudioBarPolicy.closeKey) private var closeButton = true
    var body:some View {
        Toggle("底部听视频条",isOn:$enabled)
            .accessibilityIdentifier("audio-bar-enabled")
        if enabled {
            Picker("轻点标题打开",selection:$opensAudio) {
                Text("视频详情").tag(false)
                Text("听视频").tag(true)
            }
            Toggle("显示播放条关闭按钮",isOn:$closeButton)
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

    private var session:AudioBarPolicy.Session? {
        guard let value = library.audioBarSession,phase == .active,!privacy,
              AudioBarPolicy.visible(enabled:enabled,active:library.canUseAudioBar(value),
                listenerPage:library.tab == 3,window:library.mini != nil || library.pictureOwner != nil,
                otherPlayer:library.activeVideo != nil || library.resumedVideo != nil || destination != nil,
                landscape:vertical == .compact,tablet:UIDevice.current.userInterfaceIdiom == .pad,
                conflict:library.showLogin || library.sleepFinished != nil),
              value.bookmark != nil || library.listener.audioBarPoint != nil else { return nil }
        return value
    }
    private func expand(_ value:AudioBarPolicy.Session) {
        guard session?.id == value.id,let point = value.bookmark ?? library.listener.audioBarPoint else { return }
        if opensAudio {
            library.enterAudioBar(value,play:false)
        } else {
            // Returning to video is independent of the autoplay preference.
            // An idle bookmark stays paused; a live listener hands off its
            // current intent to the exact part before the old player stops.
            if value.bookmark == nil { library.listener.pause() }
            destination = Destination(scope:value.scope,point:point)
        }
    }
    func body(content:Content) -> some View {
        let current = session
        return content
            .tabViewBottomAccessory(isEnabled:current != nil) {
                if let current {
                    AudioBarRow(session:current,expand:{ expand(current) }).id(current.id)
                }
            }
            .fullScreenCover(item:$destination) { target in
                NavigationStack {
                    if target.scope.accepts(library.historyScope,loggedIn:library.account?.id),
                       !library.privacy.locked,!privacy {
                        DetailPlayer(item:target.point.item,jump:target.point.position,exactEntry:true,
                                     firstPlay:target.point.playing,finishRestore:{
                            if destination?.id == target.id { destination = nil }
                        })
                    }
                }
            }
            .onChange(of:library.historyScope) { destination = nil }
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

private struct AudioBarRow:View {
    let session:AudioBarPolicy.Session
    let expand:() -> Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage(AudioBarPolicy.closeKey) private var closeButton = true
    private var active:Bool { phase == .active && library.canUseAudioBar(session) }
    private var inline:Bool { placement == .inline }
    private func dismiss() {
        if active { library.dismissAudioBar(session) }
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
        if let point = session.bookmark ?? library.listener.audioBarPoint {
            HStack(spacing:2) {
                Button {
                    if active { expand() }
                } label: {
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
                if !inline,session.bookmark == nil { skip(-1) }
                Button {
                    guard active else { return }
                    if session.bookmark != nil { library.enterAudioBar(session,play:true) }
                    else { library.listener.toggle() }
                } label: {
                    Image(systemName:point.playing ? "pause.fill" : "play.fill").frame(width:40,height:40)
                }
                .accessibilityLabel(point.playing ? "暂停" : "继续收听")
                .accessibilityIdentifier("audio-bar-toggle")
                if !inline,session.bookmark == nil { skip(1) }
                if !inline,closeButton {
                    Button(action:dismiss) { Image(systemName:"xmark").frame(width:36,height:40) }
                        .accessibilityLabel("暂停并关闭播放条")
                        .accessibilityIdentifier("audio-bar-close")
                }
            }
            .padding(.horizontal,10).buttonStyle(.plain)
            .contextMenu {
                Button("暂停并关闭播放条",systemImage:"xmark",action:dismiss)
            }
        }
    }
}
