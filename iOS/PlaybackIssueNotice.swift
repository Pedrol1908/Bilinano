// GPL-3.0 · VideoPlayerOverlay, PlaybackSettingsScreen and VideoPlayerState.
import SwiftUI

@MainActor @Observable final class PlaybackIssues {
    @ObservationIgnored private var tracker = PlaybackIssuePolicy()
    @ObservationIgnored private var active = false
    private(set) var events:[String] = []
    private(set) var signal:PlaybackIssuePolicy.Signal?
    func clear() {
        guard active else { return }
        active = false
        tracker = PlaybackIssuePolicy()
        publish()
    }
    func hide() {
        guard active else { return }
        tracker.cancelMonitoring()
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

struct PlaybackIssueNotice:View {
    let engine:Transport
    @AppStorage(PlaybackIssuePolicy.key) private var enabled = PlaybackIssuePolicy.defaultEnabled
    @AppStorage("privateMode") private var hidden = false
    @Environment(\.scenePhase) private var phase
    @State private var copied = false
    var body:some View {
        Group {
            if enabled,!hidden,phase == .active,let signal = engine.playbackIssues.signal,engine.logPair != nil,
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
        .onChange(of:engine.playbackIssues.signal) { copied = false }
        .onChange(of:phase) { if phase != .active { engine.playbackIssues.hide() } }
        .onChange(of:enabled && !hidden) { if !enabled || hidden { engine.playbackIssues.clear() } }
    }
}
