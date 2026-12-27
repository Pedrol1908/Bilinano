// GPL-3.0 · NearbyReceiveStageOverlay, NearbyFlightMotion, NearbyTransferStatusPill.
import SwiftUI

private struct NearbyDrop:AnimatableModifier {
    var progress,out,drag:Double
    let exit:NearbyStagePolicy.Exit?
    let travel:Double
    let reduced:Bool
    var animatableData:AnimatablePair<Double,AnimatablePair<Double,Double>> {
        get { .init(progress,.init(out,drag)) }
        set { progress = newValue.first; out = newValue.second.first; drag = newValue.second.second }
    }
    func body(content:Content) -> some View {
        let pose = NearbyStagePolicy.pose(progress:progress,travel:travel,dragY:drag,exit:exit,out:out,reduced:reduced)
        content
            .overlay {
                if pose.ring > 0 {
                    RoundedRectangle(cornerRadius:22).stroke(.white.opacity(pose.ring),lineWidth:2)
                        .scaleEffect(1+0.09*progress).allowsHitTesting(false)
                }
            }
            .blur(radius:pose.blur*5)
            .rotation3DEffect(.degrees(pose.tilt),axis:(x:1,y:0,z:0),perspective:0.5)
            .scaleEffect(pose.scale).offset(y:pose.y).opacity(pose.alpha)
    }
}

struct NearbyReceiveStage:View {
    private typealias P = NearbyStagePolicy
    let question:NearbySession.Decision
    let video:NearbyPolicy.Video
    let inPanel:Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("reduceMotion") private var appReduced = false
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("liveDanmaku") private var liveDanmaku = true
    @State private var choice:P.Choice
    @State private var pending:P.Reply?
    @State private var drop = 0.0
    @State private var out = 0.0
    @State private var dy = 0.0
    @GestureState private var dragging = false
    private let session = NearbySession.shared

    init(question:NearbySession.Decision,video:NearbyPolicy.Video,inPanel:Bool) {
        self.question = question
        self.video = video
        self.inPanel = inPanel
        _choice = State(initialValue:P.Choice(video))
    }
    private var reduced:Bool { reduceMotion || appReduced }
    private var local:Bool { video.mediaType == "live" ? liveDanmaku : danmaku }
    private var active:Bool {
        phase == .active && !privateMode && library.ready && !library.privacy.locked && !library.showLogin &&
            session.enabled && session.owns(library) && session.panel == inPanel &&
            session.decision?.id == question.id && question.verification == nil && question.video == video &&
            session.peers.contains { $0.pin == question.peer.pin }
    }
    private func begin(_ exit:P.Exit) {
        guard pending == nil,active else { return }
        pending = P.Reply(id:question.id,exit:exit,replaces:session.replacesPlayback,
                          choice:choice.answer(video,local:local))
    }
    private func reset() {
        pending = nil
        dy = 0
        out = 0
    }
    private func submit(_ reply:P.Reply) async {
        guard !Task.isCancelled,active else { return }
        if !reduced {
            let ms = reply.exit == .accept ? P.acceptMS : P.rejectMS
            withAnimation(.easeInOut(duration:Double(ms)/1000)) { out = 1 }
            do { try await Task.sleep(for:.milliseconds(ms)) } catch { return }
        }
        guard !Task.isCancelled,pending == reply else { return }
        // The content being replaced can change during the exit animation.
        // Require a new action if the original tap did not show that warning.
        guard active,reply.allows(current:session.decision?.id,replaces:session.replacesPlayback) else {
            reset()
            return
        }
        if reply.exit == .reject { session.answer(false); return }
        let final = reply.choice.answer(video,local:local)
        session.answer(true,listen:final.listen,sync:final.sync)
    }
    private var gesture:some Gesture {
        DragGesture(minimumDistance:10,coordinateSpace:.global)
            .updating($dragging) { _,state,_ in state = true }
            .onChanged { point in
                guard !reduced,pending == nil,abs(point.translation.height) > abs(point.translation.width) else { return }
                dy = P.drag(point.translation.height)
            }
            .onEnded { point in
                if P.reject(dx:point.translation.width,dy:point.translation.height,velocity:point.velocity.height) {
                    begin(.reject)
                } else {
                    withAnimation(reduced ? nil : .spring(duration:0.3,bounce:0.16)) { dy = 0 }
                }
            }
            .exclusively(before:TapGesture().onEnded { begin(.accept) })
    }
    private func card(_ layout:P.Layout) -> some View {
        let cover = NearbyPolicy.cover(video.cover)
        let headline = NearbyPolicy.clean(video.title,200).or(video.key)
        let position = video.mediaType == "live" ? "直播" : Format.clock(video.positionMs/1000)
        let subtitle = [position,video.preferenceSummary(speed:true)].filter { !$0.isEmpty }.joined(separator:" · ")
        return ZStack(alignment:.bottomLeading) {
            if !cover.isEmpty { Cover(cover) }
            else {
                Rectangle().fill(Color.accentColor.gradient)
                    .overlay { Image(systemName:choice.listen ? "headphones" : "play.rectangle.fill").font(.largeTitle) }
            }
            LinearGradient(colors:[.clear,.black.opacity(0.88)],startPoint:.top,endPoint:.bottom)
            VStack(alignment:.leading,spacing:5) {
                Text(verbatim:headline).font(.headline).lineLimit(2)
                Label(subtitle,systemImage:choice.listen ? "headphones" : "play.fill")
                    .font(.subheadline.monospacedDigit().weight(.medium)).lineLimit(2)
            }.padding(layout.compact ? 12 : 18)
        }
        .foregroundStyle(.white)
        .frame(width:layout.cardWidth,height:max(layout.compact ? 116 : 146,layout.cardWidth*9/16))
        .clipShape(.rect(cornerRadius:22))
        .contentShape(.rect(cornerRadius:22))
        .overlay { RoundedRectangle(cornerRadius:22).strokeBorder(.white.opacity(0.22)) }
        .shadow(color:.black.opacity(0.24),radius:18,y:8)
        .highPriorityGesture(gesture)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:headline + "，" + subtitle))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(session.replacesPlayback ? "确认后会切换本机播放内容" : "点按继续播放")
        .accessibilityAction { begin(.accept) }
        .modifier(NearbyDrop(progress:drop,out:out,drag:dy,exit:pending?.exit,
                             travel:layout.travel,reduced:reduced))
        .accessibilityIdentifier("nearby-receive-card")
    }
    @ViewBuilder private var options:some View {
        if video.mediaType == "video" {
            Picker("接力方式",selection:$choice.listen) {
                Text("画面续播").tag(false)
                Text("继续纯听").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("nearby-receive-mode")
        }
        if choice.canSync(video,local:local),let enabled = video.danmakuEnabled {
            Toggle(enabled ? "跟随对方开启弹幕" : "跟随对方关闭弹幕",isOn:$choice.sync)
                .font(.subheadline).accessibilityIdentifier("nearby-receive-danmaku")
        }
        Text("使用本机账号和播放权限。本机确认起播后，才会通知原设备暂停。")
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal:false,vertical:true)
    }
    private var actions:some View {
        let stack = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:8)) : AnyLayout(HStackLayout(spacing:12))
        return stack {
            Button("拒绝",role:.cancel) { begin(.reject) }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .accessibilityIdentifier("nearby-receive-reject")
            Button { begin(.accept) } label: {
                Label(choice.listen ? "继续纯听" : "继续播放",systemImage:choice.listen ? "headphones" : "play.fill")
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .accessibilityIdentifier("nearby-receive-accept")
        }.controlSize(.large)
    }
    private func stage(_ proxy:GeometryProxy) -> some View {
        let layout = P.Layout(width:proxy.size.width,height:proxy.size.height,largeType:typeSize.isAccessibilitySize)
        let peer = question.peer
        let visible = reduced ? 1 : drop*(1-out)
        return ZStack {
            Color.black.opacity(0.54*visible)
                .background { if !reduceTransparency && !reduced { Rectangle().fill(.thinMaterial).opacity(visible) } }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            ScrollView {
                VStack(spacing:layout.compact ? 10 : 18) {
                    HStack(spacing:8) {
                        Image(systemName:peer.deviceType == "tv" ? "tv" : peer.deviceType == "tablet" ? "ipad" : "iphone")
                        Text(verbatim:"来自 " + peer.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    }
                    .padding(.horizontal,16).padding(.vertical,10)
                    .background(.regularMaterial,in:.capsule)
                    .opacity(visible)
                    if session.replacesPlayback {
                        Label("确认后将切换本机正在播放的内容。",systemImage:"arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                            .foregroundStyle(.white).padding(.horizontal,12).padding(.vertical,8)
                            .background(.black.opacity(0.65),in:.rect(cornerRadius:14))
                            .frame(maxWidth:layout.cardWidth).opacity(visible)
                    }
                    card(layout)
                    VStack(spacing:12) {
                        options
                        actions
                    }
                    .padding(layout.compact ? 12 : 16)
                    .frame(width:layout.cardWidth)
                    .background(.regularMaterial,in:.rect(cornerRadius:22))
                    .opacity(visible)
                    if !layout.compact {
                        Label("上滑卡片退回",systemImage:"chevron.up")
                            .font(.footnote).foregroundStyle(.white).opacity(visible)
                    }
                }
                .frame(maxWidth:.infinity)
                .padding(.vertical,12)
                .frame(minHeight:proxy.size.height)
                .background {
                    Color.clear.contentShape(Rectangle()).onTapGesture { begin(.reject) }
                        .accessibilityHidden(true)
                }
                .disabled(pending != nil || !active)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
    var body:some View {
        GeometryReader { proxy in stage(proxy) }
            .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { begin(.reject) }
            .privacySensitive()
            .onAppear {
                withAnimation(reduced ? nil : .linear(duration:Double(P.incomingMS)/1000)) { drop = 1 }
            }
            .onChange(of:phase) { if phase != .active { reset() } }
            .onChange(of:dragging) {
                if !dragging,pending == nil,dy != 0 {
                    withAnimation(reduced ? nil : .spring(duration:0.3,bounce:0.16)) { dy = 0 }
                }
            }
            .onChange(of:reduced) { if reduced { dy = 0; drop = 1 } }
            .task(id:pending) { if let pending { await submit(pending) } }
    }
}

struct NearbyReceiptView:View {
    let receipt:NearbySession.Receipt
    private let session = NearbySession.shared
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    var body:some View {
        let failed = receipt.success == false
        let heading = receipt.success == true ? "已接续播放" : failed ? "接力未完成" : "正在准备接力"
        let title = NearbyPolicy.clean(receipt.video.title,160).or(receipt.video.key)
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                if let success = receipt.success {
                    Image(systemName:success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.title2).foregroundStyle(success ? Color.green : Color.orange)
                } else { ProgressView() }
                VStack(alignment:.leading,spacing:3) {
                    Text(verbatim:heading + " · " + receipt.peer.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(verbatim:title).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading)
                if receipt.success == nil {
                    Button("取消") {
                        guard session.owns(library),phase == .active,session.receiving,
                              session.receipt?.id == receipt.id,session.receipt?.success == nil else { return }
                        session.cancel()
                    }.buttonStyle(.borderless).accessibilityIdentifier("nearby-receive-cancel")
                }
            }
            if failed {
                Text("未确认本机起播。请检查网络和播放权限，再从设备接力中重试。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if receipt.success == nil {
                ProgressView(value:min(1,max(0,session.progress)))
            }
        }
        .padding(13).background(.regularMaterial,in:.rect(cornerRadius:18))
        .frame(maxWidth:420).accessibilityIdentifier("nearby-receive-status")
    }
}
