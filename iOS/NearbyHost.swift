// GPL-3.0 · NearbyHandoffHost, NearbyReceiveStageOverlay and NearbyRemotePlaybackBanner.
import SwiftUI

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
    private func attach() { NearbySession.shared.attach(library,visible:phase == .active) }
    func body(content:Content) -> some View {
        content
            .overlay(alignment:.top) {
                if library.resumedVideo == nil { NearbyBanner().environment(library) }
            }
            .onChange(of:phase,initial:true) { if phase != .inactive { attach() } }
            .onChange(of:library.ready) { attach() }
            .onChange(of:library.historyScope) { attach() }
            .onChange(of:library.privacy.locked) { attach() }
            .onChange(of:library.showLogin) { attach() }
            .onChange(of:privateMode) { attach() }
    }
}

struct NearbyDecision:View {
    let session:NearbySession
    @State private var listen = false
    @State private var sync = false
    @Environment(\.scenePhase) private var phase
    var body:some View {
        if let question = session.decision {
            VStack(alignment:.leading,spacing:12) {
                if let verification = question.verification {
                    Label("与 \(question.peer.name) 配对",systemImage:"lock.shield")
                        .font(.headline)
                    Text("请在两台设备上逐组核对校验码。全部相同且确认是自己的设备后，再分别允许配对。")
                        .font(.subheadline)
                    let words = verification.split(separator:" ")
                    VStack(spacing:5) {
                        Text(verbatim:words.prefix(4).joined(separator:"  "))
                        Text(verbatim:words.suffix(4).joined(separator:"  "))
                    }
                    .font(.system(.title3,design:.monospaced,weight:.bold))
                    .minimumScaleFactor(0.65).lineLimit(1).frame(maxWidth:.infinity)
                    .padding(.vertical,14).background(.quaternary,in:.rect(cornerRadius:14))
                } else if let video = question.video {
                    Label("从 \(question.peer.name) 继续播放",systemImage:PlayerNearbyUI.icon).font(.headline)
                    HStack(spacing:12) {
                        if !video.cover.isEmpty {
                            Cover(video.cover).frame(width:96,height:56).clipShape(.rect(cornerRadius:10))
                        }
                        VStack(alignment:.leading,spacing:4) {
                            Text(verbatim:NearbyPolicy.clean(video.title,200).or(video.key))
                                .font(.subheadline.bold()).lineLimit(2)
                            Text(video.mediaType == "live" ? "直播" :
                                 "\(Format.clock(video.positionMs / 1000))  ·  \(video.speed.formatted())×")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if video.mediaType == "video" {
                        Picker("播放方式",selection:$listen) {
                            Text("画面续播").tag(false)
                            Text("继续纯听").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    if let enabled = video.danmakuEnabled {
                        Toggle(enabled ? "接续时打开弹幕" : "接续时关闭弹幕",isOn:$sync)
                    }
                    Text("使用本机的账号和播放权限。确认本机开始播放后，才会通知原设备暂停。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("拒绝",role:.cancel) { session.answer(false) }.buttonStyle(.bordered)
                    Spacer()
                    Button(question.verification != nil ? "一致，允许配对" : "接力续播") {
                        guard phase == .active,session.decision?.id == question.id else { return }
                        session.answer(true,listen:listen,sync:sync)
                    }.buttonStyle(.borderedProminent).disabled(phase != .active)
                }
            }
            .padding(.vertical,6).privacySensitive()
            .onChange(of:question.id,initial:true) {
                listen = question.video?.audioOnly == true && question.video?.mediaType == "video"
                sync = false
            }
        }
    }
}

struct NearbyBanner:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("privateMode") private var hidden = false
    @State private var dismissed:Set<String> = []
    private let session = NearbySession.shared
    private var offered:NearbyPolicy.Peer? {
        guard library.activeVideo == nil,library.mini == nil,library.pictureOwner == nil else { return nil }
        return session.peers.first { peer in
            guard let video = session.remote[peer.pin],session.online.contains(peer.pin),
                  video.playing,video.key != session.current?.key else { return false }
            return !dismissed.contains(peer.pin + video.key)
        }
    }
    @ViewBuilder private var prompt:some View {
        if session.decision != nil {
            NearbyDecision(session:session).padding(16)
                .background(.regularMaterial,in:.rect(cornerRadius:22))
        } else if session.receiving {
            HStack {
                ProgressView()
                Text("正在准备接力").font(.subheadline)
                Spacer()
                Button("取消") { session.cancel() }
            }.padding(14).background(.regularMaterial,in:.capsule)
        } else {
            NearbyPreferenceBanner()
            if !session.busy,let peer = offered,let video = session.remote[peer.pin] {
                HStack(spacing:12) {
                    Button {
                        guard session.remote[peer.pin]?.key == video.key,!session.busy else { return }
                        session.pull(peer)
                    } label: {
                        HStack(spacing:10) {
                            Image(systemName:"play.circle.fill").font(.title2)
                            VStack(alignment:.leading,spacing:2) {
                                Text("接力续播 · \(peer.name)").font(.caption.bold())
                                Text(verbatim:NearbyPolicy.clean(video.title,90).or(video.key))
                                    .font(.subheadline).lineLimit(1).foregroundStyle(.primary)
                            }
                            Spacer(minLength:2)
                        }
                    }
                    Button { dismissed.insert(peer.pin + video.key) } label: {
                        Image(systemName:"xmark").frame(width:34,height:34)
                    }.accessibilityLabel("关闭接力提示")
                }.padding(12).background(.regularMaterial,in:.rect(cornerRadius:18))
            }
        }
    }
    var body:some View {
        if session.enabled,!session.panel,!hidden,!library.privacy.locked,!library.showLogin,
           phase == .active,library.ready {
            VStack(spacing:6) { prompt }
                .frame(maxWidth:450).padding(.horizontal,14).padding(.top,6)
                .shadow(color:.black.opacity(0.12),radius:12,y:6)
                .privacySensitive()
                .animation(reduce ? nil : .easeOut(duration:0.32),value:session.decision?.id)
                .onChange(of:session.online) { _,pins in
                    dismissed = dismissed.filter { key in pins.contains(where:{ key.hasPrefix($0) }) }
                }
        }
    }
}
