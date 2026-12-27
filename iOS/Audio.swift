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
                if !lyrics.isEmpty { Text(lyrics).font(.callout).lineSpacing(7).textSelection(.enabled) }
                if let url = URL(string:"https://www.bilibili.com/audio/au\(id)") { Link("打开官方音频页",destination:url) }
                Discussion(subject:Subject(id:String(id),type:14))
            }.padding().frame(maxWidth:680)
        }.navigationTitle("音频详情").navigationBarTitleDisplayMode(.inline)
            .avoidAudioBar()
            .onDisappear { player.pause() }
            .task(id:id) {
                guard let raw = try? await Service.shared.request(.getSongLyric,["sid":String(id)]).text else { return }
                if let url = raw.secureURL {
                    guard let host = url.host, host.hasSuffix(".hdslb.com") || host.hasSuffix(".bilibili.com"),
                          let (bytes,_) = try? await URLSession.shared.data(from:url),bytes.count < 512000 else { return }
                    lyrics = String(decoding:bytes,as:UTF8.self)
                } else { lyrics = raw }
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
