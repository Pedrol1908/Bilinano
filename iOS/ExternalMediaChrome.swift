// GPL-3.0 · ExternalNativePlayerOverlay and VideoProgressBar.
import SwiftUI
import AVKit

struct ExternalMediaChrome:View {
    let engine:ExternalMediaEngine
    let visit:UUID
    let live:Bool
    let tracks:ExternalMediaTracks
    let expanded:Bool
    let enabled:Bool
    @Binding var visible:Bool
    let toggleWindow:() -> Void
    let valid:(UUID) -> Bool
    @State private var drag:ExternalPlaybackPolicy.Scrub?
    @GestureState private var touching = false
    @State private var preview:Double?
    @State private var tick = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase

    private struct TimerKey:Equatable {
        let visit:UUID
        let tick:Int
        let running:Bool
    }
    private var canInteract:Bool {
        enabled && phase == .active && engine.continuity.picture == .inline && engine.error == nil
    }
    private func touch() { tick &+= 1; visible = true }
    private func cancel() { drag = nil; preview = nil }
    private func stamp(_ value:Double) -> String {
        Format.clock(Int(exactly:value.rounded(.down)) ?? 0)
    }
    private func spokenTime(_ value:Double) -> String {
        let seconds = max(0,Int(exactly:value.rounded(.down)) ?? 0)
        let hours = seconds/3600
        let minutes = seconds/60%60
        var parts:[String] = []
        if hours > 0 { parts.append("\(hours) 小时") }
        if minutes > 0 { parts.append("\(minutes) 分") }
        if seconds%60 != 0 || parts.isEmpty { parts.append("\(seconds%60) 秒") }
        return parts.joined(separator:" ")
    }
    // The scrub validates its original width through release. Crossing an
    // hour boundary must not resize the hit area under the user's finger.
    private var elapsed:some View {
        Text(verbatim:stamp(engine.duration)).hidden()
            .overlay(alignment:.trailing) {
                Text(verbatim:stamp(preview ?? engine.clock)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .fixedSize().accessibilityHidden(true)
    }
    private func seek(_ time:Double) {
        guard canInteract,valid(visit),!live,engine.duration > 0,time.isFinite else { return }
        touch()
        engine.seek(min(engine.duration,max(0,time)))
    }
    private func control(_ title:String,_ icon:String,perform:@escaping () -> Void) -> some View {
        Button {
            guard canInteract,valid(visit) else { return }
            touch()
            perform()
        } label: {
            Image(systemName:icon).font(.body.weight(.semibold))
                .frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel(Text(title)).buttonStyle(.plain)
    }
    private var progress:some View {
        let duration = engine.duration
        let position = preview ?? engine.clock
        let fraction = duration > 0 ? min(1,max(0,position/duration)) : 0
        let buffer = duration > 0 ? min(1,max(0,engine.buffered/duration)) : 0
        return GeometryReader { proxy in
            let width = proxy.size.width
            let line:CGFloat = touching ? 6 : 4
            ZStack(alignment:.leading) {
                Capsule().fill(.white.opacity(0.24)).frame(height:line)
                Capsule().fill(.white.opacity(0.38)).frame(width:width*buffer,height:line)
                Capsule().fill(Color.accentColor).frame(width:width*fraction,height:line)
                if duration > 0 {
                    Canvas { context,size in
                        for row in tracks.chapters where row.start > 0 && row.start < duration {
                            let x = size.width * row.start/duration
                            let bar = CGRect(x:x-1,y:(size.height-line)/2,width:2,height:line)
                            context.fill(Path(bar),with:.color(.black.opacity(0.8)))
                        }
                    }.allowsHitTesting(false)
                }
                Circle().fill(.white).frame(width:touching ? 16 : 11,height:touching ? 16 : 11)
                    .offset(x:max(0,width-(touching ? 16 : 11))*fraction)
            }.frame(width:width,height:proxy.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0)
                .updating($touching) { _,state,_ in state = true }
                .onChanged { value in
                    guard canInteract,valid(visit) else { return }
                    if drag == nil {
                        drag = .init(visit:visit,duration:duration,width:width)
                        touch()
                    }
                    preview = drag?.target(x:value.location.x,visit:visit,duration:engine.duration,width:width)
                }
                .onEnded { value in
                    defer { cancel() }
                    guard let target = drag?.target(x:value.location.x,visit:visit,duration:engine.duration,width:width)
                    else { return }
                    seek(target)
                })
        }.frame(height:44).allowsHitTesting(duration > 0)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("播放进度")
        .accessibilityIdentifier("external-media-progress")
        .accessibilityValue(Text(verbatim:duration > 0 ?
            "已播放 \(spokenTime(position))，共 \(spokenTime(duration))" : "正在获取视频时长"))
        .accessibilityHint(Text(duration > 0 ? "向上轻扫快进 10 秒，向下轻扫后退 10 秒" : "时长就绪后可调整进度"))
        .accessibilityAdjustableAction { direction in
            guard canInteract,valid(visit),!touching,duration > 0 else { return }
            let current = engine.resumePosition
            switch direction {
            case .increment:seek(current+10)
            case .decrement:seek(current-10)
            @unknown default:break
            }
        }
        .disabled(duration <= 0)
    }
    private var bar:some View {
        HStack(spacing:3) {
            if live {
                Button("回到直播",systemImage:"dot.radiowaves.left.and.right") {
                    guard canInteract,valid(visit) else { return }
                    touch()
                    engine.jumpToLiveEdge()
                }.font(.subheadline).buttonStyle(.plain)
                Spacer()
            } else {
                elapsed
                progress
                Text(verbatim:stamp(engine.duration)).fixedSize().accessibilityHidden(true)
            }
            if expanded { control(engine.muted ? "取消静音" : "静音",engine.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",perform:engine.toggleMute) }
            control(expanded ? "退出窗口全屏" : "窗口全屏",
                    expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    perform:toggleWindow)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal,12).padding(.top,6)
        .background(LinearGradient(colors:[.clear,.black.opacity(0.78)],startPoint:.top,endPoint:.bottom))
    }
    private var center:some View {
        let pause = engine.wantsPlay && !engine.ended
        return Button {
            guard canInteract,valid(visit) else { return }
            touch()
            if engine.wantsPlay && !engine.ended { engine.pause() } else { engine.play() }
        } label: {
            Image(systemName:engine.ended ? "arrow.counterclockwise" : pause ? "pause.fill" : "play.fill")
                .font(.title3.bold()).frame(width:52,height:52)
                .background(.black.opacity(0.54),in:Circle())
        }.buttonStyle(.plain).accessibilityLabel(engine.ended ? "重播" : pause ? "暂停" : "播放")
    }
    var body:some View {
        let key = TimerKey(visit:visit,tick:tick,running:visible && canInteract && !voiceOver &&
            engine.playing && !touching && drag == nil)
        ZStack {
            if expanded {
                ExternalMediaGestures(engine:engine,live:live,enabled:canInteract,token:visit) {
                    guard canInteract,valid(visit) else { return }
                    visible.toggle()
                    tick &+= 1
                }
            } else {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { if canInteract,valid(visit) { visible.toggle(); tick &+= 1 } }
                    .accessibilityHidden(true)
            }
            if visible || voiceOver {
                if !touching { center }
                VStack(spacing:0) {
                    Spacer(minLength:0)
                    if let value = preview {
                        Text(verbatim:stamp(value)).font(.headline.monospacedDigit())
                            .padding(.horizontal,12).padding(.vertical,5).background(.black.opacity(0.7),in:Capsule())
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    bar
                }
            }
        }
        .foregroundStyle(.white)
        .disabled(!canInteract)
        .task(id:key) {
            guard key.running else { return }
            do { try await Task.sleep(for:.milliseconds(ExternalPlaybackPolicy.controlsDelayMS)) }
            catch { return }
            if !Task.isCancelled,engine.playing,!touching,drag == nil { visible = false }
        }
        .onChange(of:voiceOver) { if voiceOver { touch() } }
        .onChange(of:engine.playing) { if !engine.playing { touch() } }
        .onChange(of:touching) { if !touching { cancel() } }
        .onChange(of:canInteract) { if !canInteract { cancel(); touch() } }
        .onChange(of:expanded) { cancel(); touch() }
        .onChange(of:visit) { cancel(); touch() }
    }
}
