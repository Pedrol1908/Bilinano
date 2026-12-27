// GPL-3.0 · NearbySendStageOverlay and NearbyFlightMotion.
import SwiftUI

struct NearbySendStage:View {
    let peer:NearbyPolicy.Peer
    let item:NearbyPolicy.Video
    let manage:() -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("reduceMotion") private var appReduced = false
    @State private var dy:CGFloat = 0
    @State private var flying = false
    @State private var sending = false
    @State private var launch:Task<Void,Never>?
    private let session = NearbySession.shared
    private var motion:Bool { !reduced && !appReduced }
    private var media:NearbyPolicy.Video? {
        guard let current = session.current,current.key == item.key,current.audioOnly == item.audioOnly,
              session.online.contains(peer.pin) else { return nil }
        return current
    }
    private var eligible:Bool { !session.busy && media != nil && phase == .active }
    private func restore() {
        launch?.cancel()
        launch = nil
        withAnimation(motion ? .spring(duration:0.32,bounce:0.15) : nil) { flying = false; dy = 0 }
    }
    private func fire(velocity:CGFloat? = nil) {
        guard !flying,!sending,eligible,let captured = media else { return }
        let duration = motion ? NearbyPolicy.Flight.seconds(velocity:velocity.map { Double($0) }) : 0.14
        withAnimation(.timingCurve(0.24,0.64,0.39,1,duration:duration)) { flying = true }
        launch = Task { @MainActor in
            do { try await Task.sleep(for:.seconds(duration)) } catch { return }
            guard !Task.isCancelled,eligible,media?.playing == captured.playing,
                  media?.speed == captured.speed else { restore(); return }
            session.send(peer,expected:captured)
            sending = session.working != nil
            if !sending { restore() }
        }
    }
    private func slide(_ height:CGFloat) -> some Gesture {
        DragGesture(minimumDistance:10).onChanged { sample in
            guard motion,eligible,!flying,abs(sample.translation.height) > abs(sample.translation.width) else { return }
            dy = max(-height*0.38,min(110,sample.translation.height))
        }.onEnded { sample in
            guard !flying else { return }
            let shift = sample.translation
            guard eligible,abs(shift.height) > abs(shift.width) else { restore(); return }
            switch NearbyPolicy.Flight.action(distance:Double(shift.height),velocity:Double(sample.velocity.height),
                                               height:Double(height)) {
            case .send:fire(velocity:sample.velocity.height)
            case .cancel:manage()
            case .stay:restore()
            }
        }
    }
    private func card(_ video:NearbyPolicy.Video,compact:Bool) -> some View {
        VStack(alignment:.leading,spacing:12) {
            if !compact {
                Cover(video.cover,symbol:video.audioOnly ? "headphones" : "play.rectangle.fill")
                    .aspectRatio(16/9,contentMode:.fit)
                    .clipShape(.rect(cornerRadius:18))
                    .overlay(alignment:.bottomTrailing) {
                        Text(video.mediaType == "live" ? "直播" : Format.clock(video.positionMs/1000))
                            .font(.caption.monospacedDigit().bold()).foregroundStyle(.white)
                            .padding(.horizontal,9).padding(.vertical,4).background(.black.opacity(0.68),in:.capsule).padding(10)
                    }
            }
            Text(verbatim:video.title.or(video.key)).font(.headline).lineLimit(2)
            if !compact {
                let items = [video.audioOnly ? "听视频" : video.mediaType == "live" ? "直播" : "视频",
                    video.qualityLabel,video.audioQualityLabel,video.audioLangLabel,
                    video.mediaType == "live" ? "" : video.speed.formatted()+"×",
                    video.danmakuEnabled.map { $0 ? "弹幕开" : "弹幕关" } ?? ""]
                Text(verbatim:items.filter { !$0.isEmpty }.joined(separator:" · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .padding(compact ? 12 : 18)
            .background(.regularMaterial,in:.rect(cornerRadius:26))
            .shadow(color:.black.opacity(0.16),radius:24,y:10).privacySensitive()
    }
    var body:some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let compact = height < 470 || type.isAccessibilitySize
            ZStack {
                if motion,!item.cover.isEmpty {
                    Cover(item.cover).blur(radius:38).opacity(0.23).allowsHitTesting(false)
                }
                VStack(spacing:12) {
                    Label(peer.name,systemImage:peer.deviceType == "tablet" ? "ipad" : "iphone")
                        .font(.headline).lineLimit(1).padding(.horizontal,18).padding(.vertical,10)
                        .background(.regularMaterial,in:.capsule)
                    Spacer(minLength:0)
                    ZStack {
                        if sending { ProgressView("等待对方确认起播").padding() }
                        card(media ?? item,compact:compact)
                            .frame(maxWidth:min(430,max(240,(height-275)*1.35)))
                            .contentShape(.rect)
                            .scaleEffect(!motion ? 1 : flying ? 0.15 : 1-min(abs(dy)/900,0.16))
                            .rotation3DEffect(.degrees(motion ? Double(dy)/14 : 0),axis:(x:1,y:0,z:0))
                            .offset(y:motion && flying ? -height*0.37 : dy)
                            .opacity(flying ? 0 : 1)
                            .gesture(slide(height))
                            .accessibilityHint("向上滑动或点立即接力，向下滑动返回设备列表")
                    }
                    Spacer(minLength:0)
                    if sending {
                        Button("取消接力",role:.cancel) { session.cancel(); restore() }.buttonStyle(.bordered)
                    } else {
                        if !compact { Text("向上滑动卡片，发送至这台设备").font(.subheadline).foregroundStyle(.secondary) }
                        Button { fire() } label: {
                            Label("立即接力",systemImage:"arrow.up.circle.fill").font(.headline)
                                .padding(.horizontal,26).padding(.vertical,5)
                        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(!eligible || flying)
                    }
                }.padding(.horizontal,22).padding(.vertical,14)
            }.frame(width:proxy.size.width,height:height).clipped()
        }
        .navigationTitle("设备接力").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.topBarLeading) { Button("设备列表",action:manage).disabled(flying && !sending) }
        }
        .onChange(of:session.working) { if sending,session.working == nil { restore(); manage() } }
        .onChange(of:media == nil) { if media == nil && !sending { restore(); manage() } }
        .onChange(of:phase) { if phase != .active { restore() } }
        .onDisappear { launch?.cancel() }
    }
}
