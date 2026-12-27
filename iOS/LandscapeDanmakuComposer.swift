// GPL-3.0 · LandscapeDanmakuComposer, PlainLandscapeDanmakuComposer and VideoPlayerOverlay.
import SwiftUI
import AVKit
import AVFAudio

// A transient color sheet can cover the entire editor in compact height.
// Pair the pause with opening/closing the input from DetailPlayer, never
// with the appearance of the keyboard or one of the style controls.
@MainActor struct LandscapeDanmakuPlayback {
    typealias Pause = DanmakuComposerPolicy.NativePause
    let engine:Transport
    let library:Library
    let seat:UUID
    let editor:DanmakuComposerPolicy.Visit

    private var outputs:[String] {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        guard ports.allSatisfy({ !$0.uid.isEmpty && $0.portType != .airPlay }) else { return [] }
        return ports.map { $0.portType.rawValue + "|" + $0.uid }.sorted()
    }
    private var identity:PlaybackLifetimePolicy.Identity? {
        let source = editor.source
        guard UIApplication.shared.applicationState == .active,
              let scene = engine.customScreen?.window?.windowScene,scene.activationState == .foregroundActive,
              library.activeVideo === engine,library.ready,!library.privacy.locked,!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode"),library.sleepFinished == nil,
              engine.inFullScreen,engine.ready,!engine.busy,!engine.live,!engine.offline,!engine.portraitPager,
              !engine.requestingPicture,!engine.inPictureInPicture,!engine.controlsLocked,
              !engine.usingProjection,!engine.dlna.active,!engine.dlna.busy,!engine.player.isExternalPlaybackActive,
              engine.error == nil,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.captionSeekPending,engine.dragPreview == nil,!engine.heldRate.pressing,
              engine.player.currentItem?.status == .readyToPlay,
              engine.seat.detail == seat,let pair = engine.logPair,let scope = source.scope,
              let item = engine.source,item.key == source.key,item.aid == source.aid,item.cid == source.cid,
              let user = library.account?.id,scope.accepts(library.historyScope,loggedIn:user),
              engine.postingTarget(for:item,user:user) == source else { return nil }
        return .init(media:item.key,scope:scope,player:source.session,pair:pair,detail:seat,
                     route:engine.outputRevision,window:scene.session.persistentIdentifier,seek:engine.seekRevision,
                     deadline:engine.countdown,afterCurrent:engine.afterCurrent)
    }
    func begin() -> Pause {
        var pause = Pause()
        let player = engine.player
        let moving = player.timeControlStatus == .playing && player.rate > 0
        if pause.begin(editor,identity:identity,outputs:outputs,playing:moving,requested:engine.tapPlaybackIntent,
                       position:player.currentTime().seconds,duration:engine.duration) {
            engine.pause()
            pause.paused(engine.currentInlineCommand)
        }
        return pause
    }
    func finish(_ claim:Pause) {
        var pause = claim
        let player = engine.player
        let stopped = !engine.playing && !engine.buffering && !engine.toggleWillPause &&
            player.timeControlStatus == .paused && player.rate == 0 && !AVAudioSession.sharedInstance().isOtherAudioPlaying
        if pause.finish(editor,identity:identity,command:engine.currentInlineCommand,outputs:outputs,
                        position:player.currentTime().seconds,duration:engine.duration,stopped:stopped) {
            engine.play()
        }
    }
}

struct LandscapeDanmakuComposer<StylePanel:View>:View {
    @Binding var text:String
    let sending,canSubmit,attention:Bool
    let error:String?
    let cancel,send:() -> Void
    @ViewBuilder let settings:() -> StylePanel
    @State private var style = false
    @FocusState private var focus:Bool
    @Environment(\.scenePhase) private var phase

    private func showKeyboard() {
        guard !sending,phase == .active else { return }
        style = false
        focus = true
    }
    private func closeEditor() {
        guard !sending,phase == .active else { return }
        focus = false
        cancel()
    }
    private func back() {
        if style { showKeyboard() }
        else { closeEditor() }
    }
    private func sendIfReady() {
        guard canSubmit,!sending,phase == .active else { return }
        send()
    }

    private var styleButton:some View {
        Button {
            if style { showKeyboard() }
            else { focus = false; style = true }
        } label: {
            Text("A").underline().font(.title2.bold()).frame(width:44,height:44)
                .foregroundStyle(style ? Color.accentColor : Color.white)
        }
        .accessibilityLabel(style ? "返回输入" : "弹幕样式")
        .accessibilityIdentifier("danmaku_landscape_style_toggle")
    }
    @ViewBuilder private var clearButton:some View {
        if !text.isEmpty {
            Button { text = ""; showKeyboard() } label: {
                Image(systemName:"xmark.circle.fill").frame(width:44,height:44)
            }.accessibilityLabel("清空弹幕")
        }
    }
    private func input(narrow:Bool) -> some View {
        VStack(spacing:4) {
            HStack(spacing:4) {
                if !narrow { styleButton }
                TextField("发个友善的弹幕见证当下",text:$text)
                    .focused($focus).submitLabel(.send).onSubmit { if !style { sendIfReady() } }
                    .onChange(of:focus) { if focus { style = false } }
                    .font(.body).padding(.horizontal,14).frame(minHeight:42)
                    .background(Color.white,in:.capsule).environment(\.colorScheme,.light)
                    .foregroundStyle(Color.black)
                    .accessibilityIdentifier("danmaku_landscape_composer_input")
                if !narrow { clearButton }
                Button(action:sendIfReady) {
                    Group {
                        if sending { ProgressView().tint(.white) }
                        else if attention { Text("关注按钮").font(.caption.bold()) }
                        else { Image(systemName:"paperplane.fill").font(.title3) }
                    }.frame(minWidth:44,minHeight:44)
                }
                .disabled(!canSubmit).opacity(canSubmit || sending ? 1 : 0.48)
                .accessibilityLabel(attention ? "确认发送关注按钮" : "发送弹幕")
                .accessibilityIdentifier("danmaku_landscape_send")
                Button(action:closeEditor) { Image(systemName:"xmark").frame(width:44,height:44) }
                    .accessibilityLabel("取消发送")
            }
            if narrow {
                HStack { styleButton; Spacer(); clearButton }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
        }
    }
    var body:some View {
        GeometryReader { geo in
            ZStack(alignment:.bottom) {
                Color.black.opacity(0.28).ignoresSafeArea()
                    .onTapGesture { closeEditor() }.accessibilityHidden(true)
                VStack(spacing:4) {
                    input(narrow:geo.size.width < 320)
                    if style {
                        ScrollView {
                            VStack(alignment:.leading,spacing:14) {
                                settings()
                                Button("返回输入",systemImage:"keyboard") { showKeyboard() }
                                    .accessibilityIdentifier("danmaku-landscape-back-to-input")
                            }
                                .pickerStyle(.segmented).padding(.vertical,6)
                        }.frame(maxHeight:max(70,min(244,geo.size.height-120)))
                    }
                }
                .padding(.horizontal,10).padding(.vertical,6)
                .frame(maxWidth:450)
                .foregroundStyle(.white)
                .background(Color(white:0.12),in:.rect(cornerRadius:14))
                .environment(\.colorScheme,.dark)
                .padding(.bottom,4)
                .disabled(sending)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { back() }
            .onKeyPress(.escape) { back(); return .handled }
        }
        .task { await Task.yield(); if !Task.isCancelled,!style { showKeyboard() } }
        .onDisappear { focus = false }
    }
}

// The measured slot is separate from screen width. Don't let a short,
// wide display turn the input capsule into a vertical sliver.
struct DanmakuControlSlot:View {
    let width:CGFloat
    let logged:Bool
    let perform:() -> Void
    var body:some View {
        GeometryReader { geo in
            let control = DanmakuComposerPolicy.control(width:width,space:geo.size.width)
            if control != .menu {
                Button(action:perform) {
                    HStack(spacing:6) {
                        Image(systemName:"square.and.pencil")
                        if control == .capsule {
                            Text(logged ? "发个友善的弹幕见证当下" : "登录后发送弹幕")
                                .font(.caption).lineLimit(1)
                        }
                    }
                    .padding(.horizontal,10).frame(minHeight:32)
                    .background(.white.opacity(0.16),in:.capsule)
                    .frame(minHeight:44).contentShape(Rectangle())
                }
                .accessibilityLabel(logged ? "发送弹幕" : "登录后发送弹幕")
                .accessibilityIdentifier("danmaku-control-bar-composer")
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.frame(minWidth:0,maxWidth:.infinity,minHeight:44,maxHeight:44).layoutPriority(-1)
    }
}
