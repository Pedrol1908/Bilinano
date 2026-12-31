// SPDX-License-Identifier: GPL-3.0-or-later
// ExternalMediaPlayerScreen.kt. AVKit controls the clock. No independent
// animation timer, synthetic advance while buffering or implicit seeks.
import SwiftUI

struct ExternalMediaTrackOverlay:View {
    let tracks:ExternalMediaTracks
    let clock:Double
    let showBullets:Bool
    let caption:Int?
    @Environment(ExternalMediaCaptionSession.self) private var session

    private var subtitle:String? {
        guard let track = tracks.track(caption) else { return nil }
        if track.remote != nil { return session.text(for:track,at:clock) }
        return track.cues.text(at:clock)
    }
    var body:some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack(alignment:.bottom) {
                if showBullets,!tracks.bullets.isEmpty {
                    Canvas { context,size in
                        draw(in:&context,size:size)
                    }.accessibilityHidden(true)
                }
                if let subtitle {
                    Text(verbatim:subtitle)
                        .font(.system(size:min(22,max(13,width/26)),weight:.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .lineLimit(4).minimumScaleFactor(0.75)
                        .padding(.horizontal,12).padding(.vertical,6)
                        .background(.black.opacity(0.68),in:RoundedRectangle(cornerRadius:8))
                        .padding(.horizontal,18).padding(.bottom,min(72,height*0.2))
                }
            }.frame(width:width,height:height,alignment:.bottom)
        }.clipped().allowsHitTesting(false)
    }
    private func draw(in context:inout GraphicsContext,size:CGSize) {
        guard size.width >= 60,size.height >= 50,size.width.isFinite,size.height.isFinite else { return }
        let width = Double(size.width)
        let timing = DanmakuFlow().timing(width:width)
        let font = min(24,max(14,size.width/24))
        let line = font * (64.0/48)
        let top = line/2+5
        let bottom = size.height - (caption == nil ? line/2+10 : min(72,size.height*0.2)+2.5*line)
        guard bottom >= top else { return }
        let laneCount = max(1,min(12,Int((bottom-top)/line)+1))
        let bounds = CGRect(origin:.zero,size:size)
        let rows = tracks.activeBullets(at:clock,lookback:timing.lookback)
        // Fixed comments reserve a distinct top or bottom line. The scroll
        // layer uses the same width / catch-up test as the native player.
        let hasTop = rows.contains { $0.mode == 5 && clock-$0.start < timing.pinned }
        let hasBottom = rows.contains { $0.mode == 4 && clock-$0.start < timing.pinned }
        let first = hasTop ? 1 : 0
        let count = max(0,laneCount-first-(hasBottom ? 1 : 0))
        var occupied = Array(repeating:DanmakuLane(),count:count)
        var pins = Set<Int>()
        for row in rows {
            let pinned = timing.isPinned(row.mode)
            guard let progress = timing.progress(clock-row.start,pinned:pinned) else { continue }
            if pinned {
                if pins.contains(row.mode) || (laneCount == 1 && !pins.isEmpty) { continue }
            } else if !occupied.contains(where:{
                $0.accepts(at:row.start,width:0,reverse:false,viewport:width,duration:timing.scroll)
            }) { continue }
            let alpha = Double((row.color >> 24) & 255)/255
            guard alpha > 0 else { continue }
            let text = String(row.text.prefix(512)).split(whereSeparator:\.isNewline).joined(separator:" ")
            var label = context.resolve(Text(verbatim:text).font(.system(size:font,weight:.semibold)))
            let metrics = label.measure(in:CGSize(width:12_000,height:line*2))
            guard metrics.height <= line,metrics.width > 0 else { continue }
            let center:CGPoint
            if pinned {
                pins.insert(row.mode)
                center = CGPoint(x:bounds.midX,y:row.mode == 4 ? bottom : top)
            } else {
                guard let lane = occupied.firstIndex(where:{
                    $0.accepts(at:row.start,width:Double(metrics.width),reverse:false,viewport:width,duration:timing.scroll)
                }),let x = DanmakuLane.center(in:bounds,width:metrics.width,progress:progress,reverse:false) else { continue }
                occupied[lane] = DanmakuLane(start:row.start,width:Double(metrics.width))
                center = CGPoint(x:x,y:top+CGFloat(first+lane)*line)
            }
            label.shading = .color(Color.black.opacity(0.82*alpha))
            for step in [-0.9,0.9] {
                context.draw(label,at:CGPoint(x:center.x+CGFloat(step),y:center.y))
                context.draw(label,at:CGPoint(x:center.x,y:center.y+CGFloat(step)))
            }
            label.shading = .color(Color(pai:row.color).opacity(alpha))
            context.draw(label,at:center)
        }
    }
}

struct ExternalMediaTrackControls:View {
    let tracks:ExternalMediaTracks
    @Binding var showBullets:Bool
    @Binding var caption:Int?
    let seek:((Double) -> Void)?
    @Environment(ExternalMediaCaptionSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var offer:ExternalMediaCaptionSession.Offer?

    private func remoteControls(_ track:ExternalMediaTracks.Caption,_ remote:ExternalMediaTracks.Remote) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(verbatim:remote.origin).font(.footnote).foregroundStyle(.secondary)
            if session.loading {
                HStack {
                    ProgressView("正在读取字幕")
                    Spacer()
                    Button("取消") { session.reset() }
                }
            } else if session.loaded {
                Label("已加载外部字幕",systemImage:"checkmark.circle").font(.footnote)
            } else {
                if let issue = session.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                Button(session.issue == nil ? "加载这条外部字幕" : "重新加载字幕",systemImage:"arrow.down.circle") {
                    guard phase == .active,caption == track.id else { return }
                    offer = .init(generation:session.generation,caption:track.id,source:remote)
                }
            }
        }
        .buttonStyle(.borderless)
        .onChange(of:session.generation) { offer = nil }
        .confirmationDialog("允许本次连接字幕服务器？",isPresented:Binding(get:{ offer != nil },
            set:{ if !$0 { offer = nil } }),titleVisibility:.visible,presenting:offer) { action in
            Button("允许读取一次") {
                guard phase == .active else { return }
                session.accept(action,track:tracks.track(caption))
            }
            Button("取消",role:.cancel) {}
        } message: { action in
            Text(verbatim:action.source.origin + "\n该服务器将收到字幕文件请求和你的网络地址。本次不携带账号凭据或 Cookie，不跟随重定向。")
        }
    }

    var body:some View {
        if !tracks.bullets.isEmpty || !tracks.captions.isEmpty || tracks.validationError != nil {
            Section("外部轨道") {
                if !tracks.bullets.isEmpty {
                    Toggle(isOn:$showBullets) {
                        Label("弹幕（\(tracks.bullets.count) 条）",systemImage:"text.bubble")
                    }
                }
                if !tracks.captions.isEmpty {
                    Picker("字幕",selection:Binding(get:{ caption },set:{ next in
                        guard next != caption else { return }
                        session.reset()
                        offer = nil
                        caption = next
                    })) {
                        Text("关闭字幕").tag(nil as Int?)
                        ForEach(tracks.captions) { track in
                            Text(verbatim:track.title).tag(Optional(track.id))
                        }
                    }
                    if let track = tracks.track(caption),let remote = track.remote {
                        remoteControls(track,remote)
                    }
                }
                if let issue = tracks.validationError {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if let seek,!tracks.chapters.isEmpty {
            Section("章节") {
                ForEach(tracks.chapters) { row in
                    Button { seek(row.start) } label: {
                        HStack(spacing:10) {
                            if let color = row.color {
                                Circle().fill(Color(pai:color)).frame(width:8,height:8)
                            }
                            Text(VideoNote.stamp(Int(row.start))).font(.subheadline.monospacedDigit())
                            Text(verbatim:row.label).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName:"play.circle")
                        }
                    }.accessibilityHint("跳到此章节")
                }
            }
        }
    }
}
