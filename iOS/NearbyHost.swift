// GPL-3.0 · NearbyHandoffHost, NearbyReceiveStageOverlay and NearbyRemotePlaybackBanner.
import SwiftUI
import Observation

private struct NearbyWindowKey:EnvironmentKey {
    static let defaultValue:UUID? = nil
}
extension EnvironmentValues {
    var nearbyWindow:UUID? {
        get { self[NearbyWindowKey.self] }
        set { self[NearbyWindowKey.self] = newValue }
    }
}

// NearbyHandoffRuntime.foregroundHosts. A second scene can share Library
// with the first. Only the current presenter can show or answer an offer.
@MainActor @Observable final class NearbyPresenters {
    static let shared = NearbyPresenters()
    private struct Host {
        let id:UUID
        weak var app:Library?
    }
    @ObservationIgnored private var hosts:[Host] = []
    private(set) var foreground:UUID?
    private(set) var panel:UUID?
    private(set) var dismissed = Set<String>()
    private var scope:HistoryScope?
    private func attach(_ app:Library) {
        if scope != app.historyScope { dismissed.removeAll(); scope = app.historyScope }
        NearbySession.shared.attach(app,visible:true)
    }
    func show(_ id:UUID,_ app:Library) {
        hosts.removeAll { $0.app == nil || $0.id == id }
        hosts.append(Host(id:id,app:app))
        foreground = id
        attach(app)
    }
    func refresh(_ id:UUID,_ app:Library) {
        if foreground == id { attach(app) }
    }
    func hide(_ id:UUID,_ app:Library) {
        hosts.removeAll { $0.app == nil || $0.id == id }
        guard foreground == id else { return }
        foreground = hosts.last?.id
        if let next = hosts.last?.app { attach(next) }
        else { NearbySession.shared.attach(app,visible:false) }
    }
    func front(_ id:UUID?,_ app:Library) -> Bool {
        (id == nil || id == foreground) && NearbySession.shared.owns(app)
    }
    func openPanel(_ id:UUID,window:UUID?,app:Library) {
        if let window,hosts.contains(where:{ $0.id == window && $0.app === app }) { show(window,app) }
        guard front(window,app) else { return }
        panel = id
        NearbySession.shared.showPanel(true)
    }
    func closePanel(_ id:UUID) {
        guard panel == id else { return }
        panel = nil
        NearbySession.shared.showPanel(false)
    }
    func hideOffer(_ key:String) { dismissed.insert(key) }
    func retire(_ pins:Set<String>) {
        dismissed = dismissed.filter { key in pins.contains { key.hasPrefix($0 + ":") } }
    }
}

struct NearbyDetailButton:View {
    @Environment(Library.self) private var library
    @State private var shown = false
    var body:some View {
        Button { shown = true } label: {
            Image(systemName:PlayerNearbyUI.icon)
                .frame(width:30,height:36)
                .overlay(alignment:.topTrailing) {
                    if PlayerNearbyUI.count > 0 {
                        Circle().fill(.green).frame(width:7,height:7).padding(.top,5)
                    }
                }
        }
        .accessibilityLabel(PlayerNearbyUI.title)
        .sheet(isPresented:$shown) { NearbyPanel().environment(library) }
    }
}

struct NearbyHost:ViewModifier {
    let library:Library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var window = UUID()
    private let presenters = NearbyPresenters.shared
    private func attach() { presenters.refresh(window,library) }
    func body(content:Content) -> some View {
        content
            .overlay(alignment:.top) {
                if library.resumedVideo == nil { NearbyBanner().environment(library) }
            }
            .environment(\.nearbyWindow,window)
            .onChange(of:phase,initial:true) {
                if phase == .active { presenters.show(window,library) }
                if phase == .background { presenters.hide(window,library) }
            }
            .onDisappear { presenters.hide(window,library) }
            .onChange(of:library.ready) { attach() }
            .onChange(of:library.historyScope) { attach() }
            .onChange(of:library.privacy.locked) { attach() }
            .onChange(of:library.showLogin) { attach() }
            .onChange(of:privateMode) { attach() }
    }
}

struct NearbyDecision:View {
    let session:NearbySession
    @Environment(Library.self) private var library
    @Environment(\.nearbyWindow) private var window
    @Environment(\.scenePhase) private var phase
    @State private var answered:UUID?
    private func respond(_ id:UUID,allow:Bool) {
        guard answered != id,phase == .active,session.panel,session.decision?.id == id,
              session.decision?.verification != nil,NearbyPresenters.shared.front(window,library) else { return }
        answered = id
        session.answer(allow)
    }
    var body:some View {
        if let question = session.decision,let verification = question.verification,session.panel {
            VStack(alignment:.leading,spacing:12) {
                Label("与 \(question.peer.name) 配对",systemImage:"lock.shield").font(.headline)
                Text("请在两台设备上逐组核对校验码。全部相同且确认是自己的设备后，再分别允许配对。")
                    .font(.subheadline)
                let words = verification.split(separator:" ")
                VStack(spacing:5) {
                    Text(verbatim:words.prefix(4).joined(separator:"  "))
                    Text(verbatim:words.suffix(4).joined(separator:"  "))
                }
                .font(.system(.title3,design:.monospaced,weight:.bold))
                .minimumScaleFactor(0.6).lineLimit(1).frame(maxWidth:.infinity)
                .padding(.vertical,14).background(.quaternary,in:.rect(cornerRadius:14))
                HStack {
                    Button("拒绝",role:.cancel) { respond(question.id,allow:false) }.buttonStyle(.bordered)
                    Spacer(minLength:4)
                    Button("一致，允许配对") { respond(question.id,allow:true) }.buttonStyle(.borderedProminent)
                }.disabled(phase != .active || answered == question.id)
            }
            .padding(.vertical,6).privacySensitive()
        }
    }
}

private struct NearbyRemoteOffer:View {
    let offer:NearbyStagePolicy.Offer
    let pull:() -> Void
    let dismiss:() -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("reduceMotion") private var appReduced = false
    @State private var drag = 0.0
    private var motion:Bool { !reduced && !appReduced }
    private var subtitle:String {
        let video = offer.video
        let state = video.playing ? "正在播放" : "已暂停"
        let position = video.mediaType == "live" ? "直播" : Format.clock(video.positionMs/1000)
        return offer.peer.name + " · " + state + " · " + position
    }
    private var summary:some View {
        VStack(alignment:.leading,spacing:3) {
            Text(verbatim:subtitle).font(.caption.weight(.medium)).foregroundStyle(.tint).lineLimit(2)
            Text(verbatim:NearbyPolicy.clean(offer.video.title,140).or(offer.video.key))
                .font(.subheadline.weight(.semibold)).lineLimit(2)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var actions:some View {
        HStack(spacing:6) {
            Button("接力",action:pull).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .fixedSize(horizontal:true,vertical:false)
                .accessibilityIdentifier("nearby-remote-pull")
            Button(action:dismiss) {
                Image(systemName:"xmark").frame(width:40,height:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("关闭接力提示")
        }
    }
    var body:some View {
        VStack(spacing:6) {
            Capsule().fill(.secondary.opacity(0.4)).frame(width:28,height:3)
            ViewThatFits(in:.horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing:9) {
                        Cover(NearbyPolicy.cover(offer.video.cover),symbol:offer.video.audioOnly ? "headphones" : "play.fill")
                            .frame(width:64,height:42).clipShape(.rect(cornerRadius:9))
                        summary.frame(minWidth:119)
                        actions
                    }
                }
                VStack(alignment:.leading,spacing:8) {
                    summary
                    actions.frame(maxWidth:.infinity,alignment:.trailing)
                }
            }
        }
        .padding(.leading,12).padding(.trailing,6).padding(.vertical,9)
        .background(.regularMaterial,in:.rect(cornerRadius:18))
        .contentShape(.rect(cornerRadius:18))
        .offset(y:motion ? drag : 0).opacity(motion ? 1+drag*0.005 : 1)
        .accessibilityAction(.escape) { dismiss() }
        .simultaneousGesture(DragGesture(minimumDistance:12,coordinateSpace:.global)
            .onChanged { value in
                guard motion,abs(value.translation.height) > abs(value.translation.width) else { return }
                drag = max(-90,min(0,value.translation.height))
            }
            .onEnded { value in
                if NearbyStagePolicy.closeBanner(dx:value.translation.width,dy:value.translation.height) { dismiss() }
                withAnimation(motion ? .spring(duration:0.28,bounce:0.12) : nil) { drag = 0 }
            })
    }
}

struct NearbyBanner:View {
    @Environment(Library.self) private var library
    @Environment(\.nearbyWindow) private var window
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var appReduced = false
    @AppStorage("privateMode") private var hidden = false
    private let session = NearbySession.shared
    private let presenters = NearbyPresenters.shared
    private var current:Bool {
        session.enabled && !session.panel && !hidden && !library.privacy.locked && !library.showLogin &&
            phase == .active && library.ready && presenters.front(window,library)
    }
    private var offered:NearbyStagePolicy.Offer? {
        guard current,library.pictureOwner == nil,!session.busy,session.receipt == nil,
              !NearbyPreferenceHint.shared.showingHint else { return nil }
        return NearbyStagePolicy.offer(peers:session.peers,online:session.online,remote:session.remote,
            received:session.remoteAt,local:session.current,dismissed:presenters.dismissed)
    }
    @ViewBuilder private var status:some View {
        if let receipt = session.receipt {
            NearbyReceiptView(receipt:receipt).id(receipt.id)
        } else if session.receiving {
            ProgressView("正在准备接力").padding(12).background(.regularMaterial,in:.rect(cornerRadius:16))
        } else if NearbyPreferenceHint.shared.showingHint {
            NearbyPreferenceBanner()
        } else if let candidate = offered {
            NearbyRemoteOffer(offer:candidate,pull:{
                guard let latest = offered,latest.id == candidate.id else { return }
                session.pull(latest.peer)
            },dismiss:{
                guard current,offered?.id == candidate.id else { return }
                presenters.hideOffer(candidate.id)
            }).id(candidate.id)
        }
    }
    var body:some View {
        if current {
            Group {
                if let request = session.decision,request.verification == nil,let video = request.video,
                   session.peers.contains(where:{ $0.pin == request.peer.pin }) {
                    NearbyReceiveStage(question:request,video:video,inPanel:false).id(request.id)
                } else {
                    VStack(spacing:6) { status }
                        .frame(maxWidth:460).padding(.horizontal,14).padding(.top,6)
                        .shadow(color:.black.opacity(0.12),radius:12,y:6)
                        .animation(reduce || appReduced ? nil : .easeOut(duration:0.24),value:session.receipt?.id)
                }
            }
            .privacySensitive()
            .onChange(of:session.online) { _,pins in presenters.retire(pins) }
        }
    }
}
