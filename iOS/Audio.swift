// GPL-3.0 · BiliPai AudioRepository, MusicDetailScreen and BgmDetailScreen.
import SwiftUI
import AVKit
import AVFAudio
import UniformTypeIdentifiers

extension PlaybackAudioFocus {
    // Both DASH tracks share the process audio session. Never activate,
    // deactivate or start an AVPlayer merely to change its mixing policy.
    @MainActor static func configure(_ session:AVAudioSession,music:Bool) throws {
        let mode:AVAudioSession.Mode = music ? .default : .moviePlayback
        let mix = mixes()
        guard session.category != .playback || session.mode != mode ||
              session.categoryOptions.contains(.mixWithOthers) != mix else { return }
        let options:AVAudioSession.CategoryOptions = mix ? [.mixWithOthers] : []
        try session.setCategory(.playback,mode:mode,options:options)
    }
}

// AudioModeMusicPlayer: the listener uses the video handoff protocol.
// The independent song preview and local document player have no BV/CID.
struct PlayerNearbyButton:View {
    var listener:Transport? = nil
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var presented = false
    var body:some View {
        let key = listener?.source?.key
        let session = NearbySession.shared
        let online = PlayerNearbyUI.count
        let enabled = !privateMode && !library.privacy.locked && !library.showLogin &&
            (listener.map { PlayerNearbyUI.available($0,key:key,library:library) } ?? true)
        Button {
            guard phase == .active,enabled,!presented,!library.privacy.locked,!library.showLogin,
                  !UserDefaults.standard.bool(forKey:"privateMode") else { return }
            if let listener {
                guard listener === library.listener,PlayerNearbyUI.available(listener,key:key,library:library) else { return }
            }
            presented = true
        } label: {
            HStack {
                Label("设备接力",systemImage:PlayerNearbyUI.icon)
                Spacer(minLength:6)
                if privateMode {
                    Text("无痕模式下不可用").font(.footnote).foregroundStyle(.secondary)
                } else if online > 0 {
                    Text("\(online) 台在线").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(session.enabled ? "暂无在线设备" : "未开启").font(.footnote).foregroundStyle(.secondary)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityIdentifier(listener == nil ? "pai-settings-nearby" : "pai-listen-nearby")
        .sheet(isPresented:$presented) { NearbyPanel(preferSend:listener != nil).environment(library) }
        .onChange(of:library.historyScope) { presented = false }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { presented = false } }
        .onChange(of:privateMode) { if privateMode { presented = false } }
    }
}

struct MusicLookup: View {
    @State private var text = ""
    private var id: Int? {
        let key = text.trimmed.lowercased().split(separator:"?").first?.split(separator:"/").last.map(String.init) ?? ""
        return Int(key.hasPrefix("au") ? String(key.dropFirst(2)) : key)
    }
    var body: some View {
        Form {
            Section {
                TextField("音频编号或 au 链接",text:$text).textInputAutocapitalization(.never).autocorrectionDisabled()
                if let id, id > 0 { NavigationLink("打开音频 au\(String(id))") { SongPage(id:id) } }
            } footer: { Text("也可以从 UP 主空间的「音频」进入歌曲详情。") }
        }.navigationTitle("音频与歌词")
    }
}

struct SongPage: View {
    let id: Int
    @Environment(Library.self) private var library
    @State private var player = AVPlayer()
    @State private var lyrics = ""
    @State private var timeline = SongLyricTimeline("")
    @State private var message: String?
    @State private var working = false
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                RemoteBlock(api:.getSongInfo,params:["sid":String(id)]) { data in
                    Cover(data["cover"].text,symbol:"music.note").frame(width:220,height:220).clipShape(.rect(cornerRadius:24))
                    Text(data["title"].text).font(.title3.bold())
                    if let user = Media.author(data["uid"].int,data.first("uname","author")) {
                        NavigationLink(user.name,value:user)
                    }
                    if !data["intro"].text.isEmpty { Text(data["intro"].text).font(.subheadline) }
                }
                if player.currentItem != nil {
                    VideoPlayer(player:player).frame(height:96).clipShape(.rect(cornerRadius:12))
                } else {
                    Button("播放音频") { Task { await start() } }.buttonStyle(.borderedProminent).disabled(working)
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                if timeline.lines.isEmpty {
                    if !lyrics.isEmpty { Text(lyrics).font(.callout).lineSpacing(7).textSelection(.enabled) }
                } else {
                    SongLyricPanel(timeline:timeline,player:player,item:player.currentItem).id(id)
                    DisclosureGroup("歌词原文") {
                        Text(lyrics).font(.callout).lineSpacing(7).textSelection(.enabled)
                    }
                }
                if let url = URL(string:"https://www.bilibili.com/audio/au\(id)") { Link("打开官方音频页",destination:url) }
                Discussion(subject:Subject(id:String(id),type:14))
            }.padding().frame(maxWidth:680)
        }.navigationTitle("音频详情").navigationBarTitleDisplayMode(.inline)
            .avoidAudioBar()
            .onDisappear { player.pause() }
            .task(id:id) {
                lyrics = ""
                timeline = SongLyricTimeline("")
                guard let raw = try? await Service.shared.request(.getSongLyric,["sid":String(id)]).text else { return }
                let text:String
                if let url = raw.secureURL {
                    guard let host = url.host, host.hasSuffix(".hdslb.com") || host.hasSuffix(".bilibili.com"),
                          let (bytes,_) = try? await URLSession.shared.data(from:url),bytes.count < 512000 else { return }
                    text = String(decoding:bytes,as:UTF8.self)
                } else { text = raw }
                guard !Task.isCancelled else { return }
                let result = await Task.detached(priority:.userInitiated) { SongLyricTimeline(text) }.value
                guard !Task.isCancelled else { return }
                lyrics = text
                if result.lines.contains(where:{ !$0.text.isEmpty }) { timeline = result }
            }
    }
    private func start() async {
        working = true; defer { working = false }
        do {
            let data = try await Service.shared.request(.getSongStream,["sid":String(id),"privilege":"2","quality":"2"])
            guard let url = data["cdns"].list.compactMap({ $0.text.secureURL }).first else { throw Failure("没有可播放的音频") }
            library.listener.pause()
            let session = AVAudioSession.sharedInstance()
            try PlaybackAudioFocus.configure(session,music:true)
            try session.setActive(true)
            player.replaceCurrentItem(with:AVPlayerItem(url:url))
            player.play(); message = nil
        } catch { message = error.localizedDescription }
    }
}

// PlayerMiniActiveKaraokeLine and AppleMusicLyricsView. Only an active
// glyph run observes milliseconds. Siblings observe the line transition.
@MainActor @Observable private final class SongLyricClock {
    private(set) var active:Int?
    private(set) var milliseconds = 0
    @ObservationIgnored private weak var owner:AVPlayer?
    @ObservationIgnored private var observer:Any?
    @ObservationIgnored private var generation = UUID()

    func stop() {
        generation = UUID()
        if let observer { owner?.removeTimeObserver(observer) }
        observer = nil
        owner = nil
        active = nil
    }
    func follow(_ player:AVPlayer,item:AVPlayerItem?,timeline:SongLyricTimeline) {
        stop()
        guard let item,player.currentItem === item else { return }
        owner = player
        let token = generation
        let identity = ObjectIdentifier(item)
        sample(player.currentTime().seconds,timeline:timeline)
        observer = player.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:30),queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,self.generation == token,let owner = self.owner,
                      let current = owner.currentItem,ObjectIdentifier(current) == identity else { return }
                // Read the current player clock after a seek, never an older
                // callback's timestamp or an assumed 1x wall-clock delta.
                self.sample(owner.currentTime().seconds,timeline:timeline)
            }
        }
    }
    private func sample(_ seconds:Double,timeline:SongLyricTimeline) {
        guard let ms = timeline.time(seconds) else { active = nil; return }
        let next = timeline.active(at:ms)
        if next != active { active = next }
        if next != nil,milliseconds != ms { milliseconds = ms }
    }
}

private struct ActiveSongLyric:View {
    let line:SongLyricTimeline.Line
    let clock:SongLyricClock
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("reduceMotion") private var steady = false
    private func highlight(_ ms:Int) -> AttributedString {
        var value = AttributedString()
        func append(_ text:Substring,alpha:Double) {
            guard !text.isEmpty else { return }
            var part = AttributedString(String(text))
            part.foregroundColor = Color.accentColor.opacity(alpha)
            value.append(part)
        }
        for run in line.runs {
            let ratio = run.progress(at:ms)
            if ratio <= 0 || ratio >= 1 { append(run.text[...],alpha:ratio <= 0 ? 0.38 : 1); continue }
            // At most three ranges per span. Split on grapheme boundaries.
            let progress = ratio*Double(run.text.count)
            let count = Int(progress)
            let edge = run.text.index(run.text.startIndex,offsetBy:count)
            append(run.text[..<edge],alpha:1)
            if edge < run.text.endIndex {
                let rest = run.text.index(after:edge)
                append(run.text[edge..<rest],alpha:0.38+0.62*(progress-Double(count)))
                append(run.text[rest...],alpha:0.38)
            }
        }
        return value
    }
    var body:some View {
        if reduce || steady || contrast == .increased || line.text.utf8.count > 4096 {
            Text(line.text).foregroundStyle(Color.accentColor)
        } else {
            Text(highlight(clock.milliseconds))
        }
    }
}

private struct SongLyricPanel:View {
    let timeline:SongLyricTimeline
    let player:AVPlayer
    let item:AVPlayerItem?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("reduceMotion") private var steady = false
    @State private var clock = SongLyricClock()
    @State private var manual = false
    @State private var recenter:Task<Void,Never>?

    private func center(_ proxy:ScrollViewProxy) {
        guard !manual,!voiceOver,let current = clock.active else { return }
        withAnimation(steady || reduce ? nil : .easeOut(duration:0.25)) {
            proxy.scrollTo(current,anchor:UnitPoint(x:0.5,y:0.30))
        }
    }
    private func seek(_ line:SongLyricTimeline.Line) {
        guard phase == .active,let item,player.currentItem === item,item.status == .readyToPlay else { return }
        recenter?.cancel()
        manual = false
        let destination = timeline.destination(line,duration:item.duration.seconds)
        player.seek(to:CMTime(seconds:destination,preferredTimescale:1000),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    private func observe() {
        if phase == .active { clock.follow(player,item:item,timeline:timeline) }
        else { stop() }
    }
    private func stop() {
        recenter?.cancel()
        recenter = nil
        manual = false
        clock.stop()
    }
    var body:some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:2) {
                    ForEach(timeline.lines) { line in
                        if !line.text.isEmpty {
                            let active = line.id == clock.active
                            Button { seek(line) } label: {
                                Group {
                                    if active { ActiveSongLyric(line:line,clock:clock) }
                                    else { Text(line.text).foregroundStyle(.secondary) }
                                }
                                .font(.body.weight(active ? .semibold : .regular))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(item == nil)
                            .accessibilityLabel(line.text)
                            .accessibilityValue(Format.clock(Int(timeline.destination(line,duration:0))))
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .id(line.id)
                        }
                    }
                }
                .padding(.horizontal,14).padding(.vertical,28)
            }
            .frame(height:280)
            .background(Color.secondary.opacity(0.08),in:.rect(cornerRadius:14))
            .onChange(of:clock.active) { center(proxy) }
            .onScrollPhaseChange { _,next in
                switch next {
                case .tracking,.interacting,.decelerating:
                    recenter?.cancel()
                    manual = true
                case .idle where manual:
                    recenter?.cancel()
                    recenter = Task { @MainActor in
                        do { try await Task.sleep(for:.seconds(2)) } catch { return }
                        guard !Task.isCancelled else { return }
                        manual = false
                        center(proxy)
                    }
                default: break
                }
            }
            .onAppear { observe() }
            .onChange(of:item.map { ObjectIdentifier($0) }) { observe() }
            .onChange(of:phase) { observe() }
            .onDisappear { stop() }
        }
    }
}

struct Soundtracks: View {
    let item: Media
    @Environment(\.dismiss) private var close
    var body: some View {
        NavigationStack {
            RemoteBlock(api:.getBgmMultipleMusic,params:["aid":String(item.aid),"cid":String(item.cid)]) { data in
                List {
                    ForEach(Array(data["list"].list.enumerated()),id:\.offset) { _, row in
                        NavigationLink { SongDetail(track:row, item:item) } label: {
                            HStack {
                                Cover(row.first("cover_url","cover","mv_cover"),symbol:"music.note").frame(width:56,height:56).clipShape(.rect(cornerRadius:8))
                                VStack(alignment:.leading) {
                                    Text(row["music_title"].text).font(.headline)
                                    Text(row["actor"].text).font(.caption)
                                }
                            }
                        }
                    }
                    if data["list"].list.isEmpty { Empty("视频未标记配乐","music.note") }
                }
            }.navigationTitle("视频配乐").toolbar { Button("完成") { close() } }.destinations()
        }
    }
}
struct SongDetail: View {
    let track: Wire
    let item: Media
    private var params: [String:String] { ["music_id":track["music_id"].text,"aid":String(item.aid),"cid":String(item.cid)] }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:15) {
                RemoteBlock(api:.getBgmDetail,params:params.merging(["relation_from":"bgm_page"]) { _,new in new }, signed:true) { data in
                    Text(data["music_title"].text.or(track["music_title"].text)).font(.title.bold())
                    Text(data.first("origin_artist","origin_artist_list")).foregroundStyle(.secondary)
                    if !data["album"].text.isEmpty { LabeledContent("专辑",value:data["album"].text) }
                    if let mv = Media(Wire(["bvid":data["mv_bvid"].text,"cid":data["mv_cid"].int,"title":data["music_title"].text,"cover":data["mv_cover"].text])) {
                        VideoCard(item:mv)
                    }
                }
                if let url = track["jump_url"].text.biliLink { Link("查看官方音乐页",destination:url) }
                RemoteBlock(api:.getBgmRecommendList,params:params.merging(["pn":"1","ps":"10"]) { _,new in new }) { data in
                    ForEach(data["list"].list.compactMap { Media($0) }.distinct()) { video in VideoCard(item:video,compact:true) }
                }
            }.padding()
        }.navigationTitle("配乐详情")
    }
}

struct LocalPlayer: View {
    @State private var picking = false
    @State private var player = AVPlayer()
    @State private var file: URL?
    @State private var access = false
    @State private var message: String?
    @Environment(Library.self) private var library
    var body: some View {
        VStack(spacing:18) {
            if let file {
                VideoPlayer(player:player).frame(maxHeight:520)
                Text(file.lastPathComponent).font(.footnote)
            } else { ContentUnavailableView("选择本机媒体",systemImage:"film",description:Text("支持系统播放器可解码的视频和音频。")) }
            Button("从文件打开") { picking = true }.buttonStyle(.borderedProminent)
        }.padding().navigationTitle("本机媒体")
            .fileImporter(isPresented:$picking,allowedContentTypes:[.movie,.audio]) { result in
                do {
                    let url = try result.get()
                    release()
                    access = url.startAccessingSecurityScopedResource()
                    file = url
                    library.listener.pause()
                    player.replaceCurrentItem(with:AVPlayerItem(url:url))
                    player.play()
                } catch { message = error.localizedDescription }
            }.problem($message).onDisappear { release() }
    }
    private func release() {
        player.pause(); player.replaceCurrentItem(with:nil)
        if access { file?.stopAccessingSecurityScopedResource() }
        access = false; file = nil
    }
}
