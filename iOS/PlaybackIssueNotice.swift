// GPL-3.0 · VideoPlayerOverlay, PlaybackSettingsScreen and VideoPlayerState.
import SwiftUI

// The old AVPlayerItem is no longer seekable. These bindings belong to one
// address request, and write the new target before its response can arrive.
struct PlaybackRenewalNotice:View {
    let engine:Transport
    let control:PlaybackReissue.Control
    let hint:String
    @AppStorage("doubleTapBackwardSeconds") private var back = 0
    @AppStorage("doubleTapForwardSeconds") private var forward = 0
    @AppStorage("jumpSeconds") private var legacy = 10
    private func jump(_ delta:Int) -> some View {
        Button {
            engine.seekDuringRenewal(engine.clock + Double(delta),for:control)
        } label: {
            Image(systemName:delta < 0 ? "gobackward" : "goforward")
                .frame(minWidth:44,minHeight:44).contentShape(.rect)
        }.accessibilityLabel((delta < 0 ? "快退" : "快进") + "\(abs(delta)) 秒")
    }
    private var controls:some View {
        VStack(spacing:4) {
            HStack {
                ProgressView().tint(.white).accessibilityHidden(true)
                Text(hint).fixedSize(horizontal:false,vertical:true)
            }
            Toggle("恢复后继续播放",isOn:Binding(get:{ engine.tapPlaybackIntent },
                set:{ engine.setRenewalPlayback($0,for:control) }))
                .accessibilityIdentifier("player-renewal-play")
            if let time = control.position(engine.clock,duration:engine.duration,current:engine.renewalControl) {
                let total = engine.duration
                let label = Format.clock(Int(time)) + " / " + Format.clock(Int(total))
                HStack(spacing:4) {
                    jump(-PlayerTap.seconds(back,legacy:legacy))
                    Slider(value:Binding(get:{ time },set:{ engine.seekDuringRenewal($0,for:control) }),in:0...total)
                        .tint(.white).accessibilityLabel("恢复位置").accessibilityValue(label)
                        .accessibilityIdentifier("player-renewal-position")
                    jump(PlayerTap.seconds(forward,legacy:legacy))
                }.buttonStyle(.plain)
                Text(label).monospacedDigit().accessibilityHidden(true)
            }
        }.font(.footnote).foregroundStyle(.white).padding(10)
    }
    var body:some View {
        ViewThatFits(in:.vertical) {
            controls.fixedSize(horizontal:false,vertical:true)
            ScrollView { controls }
        }
        .background(.black.opacity(0.84),in:.rect(cornerRadius:14))
        .accessibilityElement(children:.contain)
    }
}

struct PlaybackRecoveryCopy:View {
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @State private var copied:UUID?
    @AppStorage("privateMode") private var hidden = false
    var body:some View {
        if let pair = engine.failureReportPair,!hidden {
            Button(copied == pair ? "已复制诊断" : "复制诊断") {
                guard phase == .active,let report = engine.failureReport(for:pair) else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text":report]],
                    options:[.localOnly:true,.expirationDate:Date.now.addingTimeInterval(300)])
                copied = pair
            }
            .accessibilityIdentifier("player-error-copy")
            .accessibilityHint("仅复制播放参数和恢复过程，不含视频名称、播放地址和账号")
        }
    }
}

// Both AVKit's bounded overlay and the inline player can be shorter than
// the notice at large text sizes. Keep the controls in the same scroll area.
struct PlaybackFailureNotice:View {
    let engine:Transport
    let message:String
    let link:URL?
    var information:(() -> Void)? = nil
    var signIn:(() -> Void)? = nil
    @ViewBuilder private var actions:some View {
        if let signIn,engine.loadIssue == .login || engine.loadIssue == .vip {
            Button("登录",action:signIn).accessibilityIdentifier("player-error-login")
        }
        if let choice = engine.partRecoveryChoices {
            Button(engine.retryLabel) { engine.retryPartReturn(choice,requested:false) }
                .accessibilityIdentifier(information == nil ? "full-screen-retry" : "player-retry")
            Button(choice.previousTitle + " · 按当前设置和默认配音播放") {
                engine.retryPartReturn(choice,requested:false,defaults:true)
            }.accessibilityIdentifier("player-part-reselect")
            Button("重新打开 " + choice.requestedTitle) {
                engine.retryPartReturn(choice,requested:true)
            }.accessibilityIdentifier("player-part-reopen")
        } else if engine.canRetryPlayback {
            Button(engine.retryLabel) { engine.retry() }
                .accessibilityIdentifier(information == nil ? "full-screen-retry" : "player-retry")
        }
        if engine.canLeaveCache { Button("在线播放") { engine.leaveCache() } }
        if engine.checkingMP4 { ProgressView().tint(.white).accessibilityLabel("正在检查兼容播放") }
        else if engine.canTryMP4 { Button("兼容播放") { engine.switchToMP4() } }
        else if engine.compatible { Button("恢复原线路") { engine.returnFromMP4() } }
    }
    private func notice(_ text:String) -> some View {
        VStack(spacing:8) {
            Text(text).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("player-error-reason")
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) { actions }.fixedSize(horizontal:true,vertical:false)
                VStack(spacing:6) { actions }
            }.buttonStyle(.bordered)
            ViewThatFits(in:.horizontal) {
                HStack(spacing:14) { links }.fixedSize(horizontal:true,vertical:false)
                VStack(spacing:8) { links }
            }.buttonStyle(.plain)
        }.font(.footnote).foregroundStyle(.white).tint(.white)
            .padding(12).frame(maxWidth:.infinity)
    }
    @ViewBuilder private var links:some View {
        if let information { Button("播放信息",action:information) }
        PlaybackRecoveryCopy(engine:engine)
        if let link { Link("打开官方页面",destination:link) }
    }
    private func card(_ text:String) -> some View {
        ViewThatFits(in:.vertical) {
            notice(text).fixedSize(horizontal:false,vertical:true)
            ScrollView { notice(text) }
        }
        .background(.black.opacity(0.88),in:.rect(cornerRadius:14))
        .accessibilityElement(children:.contain)
    }
    var body:some View {
        if let hold = engine.loadHold {
            TimelineView(.periodic(from:.now,by:1)) { _ in
                card(hold.message(ProcessInfo.processInfo.systemUptime))
            }
        } else { card(message) }
    }
}

@MainActor @Observable final class PlaybackIssues {
    private(set) var recovery = PlaybackRecoveryTrace()
    func record(_ step:PlaybackRecoveryTrace.Step,for source:PlaybackRecoveryTrace.Owner) {
        active = true
        recovery.record(step,for:source,now:ProcessInfo.processInfo.systemUptime)
    }
    @ObservationIgnored private var tracker = PlaybackIssuePolicy()
    @ObservationIgnored private var active = false
    private(set) var events:[String] = []
    private(set) var signal:PlaybackIssuePolicy.Signal?
    func clear() {
        guard active else { return }
        active = false
        tracker = PlaybackIssuePolicy()
        recovery = .init()
        publish()
    }
    func hide() {
        guard active else { return }
        tracker.cancelMonitoring()
        publish()
    }
    func recordFailure(_ failure:QualitySwitchFailure) {
        active = true
        tracker.recordFailure(failure,now:ProcessInfo.processInfo.systemUptime)
        publish()
    }
    func record(_ action:PlaybackIssuePolicy.Action,sample:PlaybackIssuePolicy.Sample) {
        active = true
        tracker.record(action,sample:sample,now:ProcessInfo.processInfo.systemUptime)
        publish()
    }
    func sample(_ state:PlaybackIssuePolicy.Sample) {
        active = true
        tracker.sample(state,now:ProcessInfo.processInfo.systemUptime)
        publish()
    }
    func dismiss() { tracker.dismiss(); publish() }
    private func publish() {
        if tracker.events != events { events = tracker.events }
        if signal != tracker.signal { signal = tracker.signal }
    }
    var text:String {
        events.isEmpty ? "" : "\n最近播放事件（本次播放）\n" + events.joined(separator:"\n")
    }
}

private struct QualityFailureOnceToggle:View {
    @AppStorage(QualitySwitchFailure.onceKey) private var once = false
    var body:some View {
        Toggle("只提醒一次",isOn:Binding(get:{ once },set:{ QualitySwitchFailure.setOnce($0) }))
            .accessibilityHint("关闭后清除之前的提醒记录")
            .accessibilityIdentifier("quality-failure-once")
    }
}

struct QualityFailureSettings:View {
    @AppStorage(QualitySwitchFailure.enabledKey) private var enabled = true
    var body:some View {
        Toggle("画质切换失败时提示",isOn:$enabled)
            .accessibilityIdentifier("quality-failure-enabled")
        QualityFailureOnceToggle().disabled(!enabled)
        Text("首次加载未达到优先画质或切换失败时显示原因。只提醒一次会在你关闭提示或导出后生效，关闭此选项可重新计数。")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private struct QualityFailureExport:UIViewControllerRepresentable {
    let report:String
    let done:@MainActor (Bool) -> Void
    func makeUIViewController(context:Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems:[report],applicationActivities:nil)
        controller.completionWithItemsHandler = { _,completed,_,error in
            let sent = completed && error == nil
            Task { @MainActor in done(sent) }
        }
        return controller
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}

private struct QualityFailureDialog:View {
    let engine:Transport
    let failure:QualitySwitchFailure
    @Environment(\.scenePhase) private var phase
    @AppStorage(PlaybackIssuePolicy.key) private var logging = PlaybackIssuePolicy.defaultEnabled
    @AppStorage("privateMode") private var hidden = false
    @State private var exporting = false
    private var current:Bool {
        !hidden && engine.qualityFailure?.id == failure.id && engine.logPair == failure.pair &&
            !engine.controlsLocked && !engine.inPictureInPicture && !engine.usingProjection
    }
    var body:some View {
        NavigationStack {
            Form {
                if current {
                    Section {
                        Text(failure.title).font(.headline)
                        Text(failure.message)
                    }
                    Section {
                        QualityFailureOnceToggle()
                        Toggle("记录播放问题",isOn:$logging)
                            .onChange(of:logging) { if !logging { engine.playbackIssues.clear() } }
                        Button {
                            guard current,phase == .active else { return }
                            exporting = true
                        } label: {
                            Label(logging ? "导出诊断记录" : "导出本次失败说明",systemImage:"square.and.arrow.up")
                        }
                        .accessibilityIdentifier("quality-failure-export")
                    } footer: {
                        Text(logging ? "导出内容包括本次失败说明和本视频最近的播放事件，不包含媒体地址或登录信息。" :
                             "未启用记录，仅分享本次画质或编码切换失败的说明。")
                    }
                }
            }
            .navigationTitle("播放提示").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("关闭") {
                        engine.dismissQualityFailure(failure,acknowledged:current && phase == .active)
                    }.accessibilityIdentifier("quality-failure-close")
                }
            }
        }
        .presentationDetents([.medium,.large])
        .sheet(isPresented:$exporting) {
            if current {
                QualityFailureExport(report:failure.report + (logging ? engine.playbackIssues.text : "")) { sent in
                    exporting = false
                    if sent,current { engine.dismissQualityFailure(failure,acknowledged:true) }
                }
            }
        }
    }
}

struct PlaybackIssueNotice:View {
    let engine:Transport
    @AppStorage(PlaybackIssuePolicy.key) private var enabled = PlaybackIssuePolicy.defaultEnabled
    @AppStorage("privateMode") private var hidden = false
    @Environment(\.scenePhase) private var phase
    @State private var copied = false
    @AppStorage(QualitySwitchFailure.enabledKey) private var showFailure = true
    @AppStorage(QualitySwitchFailure.onceKey) private var once = false
    @AppStorage(QualitySwitchFailure.shownKey) private var shown = false
    private var suppressed:Bool { hidden || !showFailure || (once && shown) }
    var body:some View {
        Group {
            if let failure = engine.qualityFailure,!suppressed,phase == .active,
               engine.logPair == failure.pair,!engine.controlsLocked,!engine.inPictureInPicture,
               !engine.usingProjection,engine.error == nil {
                Color.clear.frame(width:1,height:1).allowsHitTesting(false).accessibilityHidden(true)
                    .sheet(isPresented:Binding(get:{ engine.qualityFailure?.id == failure.id },set:{ visible in
                        if !visible {
                            engine.dismissQualityFailure(failure,acknowledged:!suppressed && phase == .active)
                        }
                    })) {
                        QualityFailureDialog(engine:engine,failure:failure)
                    }
            } else if enabled,!hidden,phase == .active,let signal = engine.playbackIssues.signal,engine.logPair != nil,
               !engine.controlsLocked,!engine.inPictureInPicture,!engine.usingProjection {
                HStack(spacing:8) {
                    Text(signal.title).font(.caption.bold()).lineLimit(2)
                    Button(copied ? "已复制" : "复制记录") {
                        guard enabled,!hidden,engine.logPair != nil,
                              signal == engine.playbackIssues.signal else { return }
                        UIPasteboard.general.string = engine.information.summary + engine.playbackIssues.text
                        copied = true
                    }.font(.caption.bold()).foregroundStyle(.cyan)
                    Button { engine.playbackIssues.dismiss() } label: {
                        Image(systemName:"xmark.circle.fill").frame(width:32,height:36)
                    }.accessibilityLabel("本视频不再提示此问题")
                }
                .buttonStyle(.plain).foregroundStyle(.white)
                .padding(.horizontal,10).padding(.vertical,4)
                .background(.black.opacity(0.83),in:.rect(cornerRadius:12))
                .padding(.horizontal,12).frame(maxWidth:440)
                .accessibilityIdentifier("playback-issue-notice")
            }
        }
        .onChange(of:suppressed,initial:true) {
            if suppressed,let failure = engine.qualityFailure {
                engine.dismissQualityFailure(failure,acknowledged:false)
            }
        }
        .onChange(of:engine.playbackIssues.signal) { copied = false }
        .onChange(of:phase) { if phase != .active { engine.playbackIssues.hide() } }
        .onChange(of:enabled && !hidden) { if !enabled || hidden { engine.playbackIssues.clear() } }
    }
}
