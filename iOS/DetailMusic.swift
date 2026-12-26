// GPL-3.0 · VideoDetailBgmSlot, InlineBgmSection and BgmListPickerSheet.
import SwiftUI
import AVFoundation

private struct DetailMusicLine:View {
    let title,artist,cover:String
    let compact,chevron:Bool

    var body:some View {
        HStack(spacing:10) {
            Cover(cover,symbol:"music.note").frame(width:compact ? 22 : 38,height:compact ? 22 : 38)
                .clipShape(.rect(cornerRadius:compact ? 5 : 8))
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(compact ? .footnote.weight(.medium) : .subheadline.weight(.medium))
                    .lineLimit(2).multilineTextAlignment(.leading)
                if !artist.isEmpty {
                    Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength:0)
            if chevron { Image(systemName:"chevron.forward").font(.caption.bold()).accessibilityHidden(true) }
        }
        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
    }
}

struct DetailMusicRow:View {
    let songs:[DetailMusicPolicy.Song]
    let select:(DetailMusicPolicy.Song?) -> Void

    var body:some View {
        if let first = songs.first {
            let line = DetailMusicLine(title:DetailMusicPolicy.heading(songs),artist:"",cover:first.cover,
                                      compact:true,chevron:songs.count > 1)
            Group {
                if songs.count > 1 {
                    Button { select(nil) } label: { line }
                } else if !first.music.isEmpty {
                    Button { select(first) } label: { line }
                } else if let url = first.link {
                    Link(destination:url) { line }
                } else { line }
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            .padding(.horizontal,10).background(Color.accentColor.opacity(0.08),in:.rect(cornerRadius:10))
            .accessibilityIdentifier("detail-music-row")
        }
    }
}

struct DetailMusicSheet:View {
    let engine:Transport
    let item:Media
    let request:DetailMusicPolicy.Key
    let direct:DetailMusicPolicy.Song?
    let songs:[DetailMusicPolicy.Song]
    let loading,failed:Bool
    let retry:() -> Void

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var covers:[String:String] = [:]

    private var current:Bool {
        request.scope == library.historyScope && !library.privacy.locked &&
            engine.source?.key == item.key && engine.source?.aid == request.aid
    }
    private func detail(_ song:DetailMusicPolicy.Song) -> some View {
        SongDetail(track:song.track,item:item)
            .onAppear {
                // Opening the picker is passive. Pause only upon an actual
                // song navigation, and never claim another video's engine.
                guard current,library.activeVideo === engine,engine.ready,engine.relatedPlaybackIntent,
                      !engine.inPictureInPicture,!engine.usingProjection,!engine.player.isExternalPlaybackActive,
                      engine.projectionControlID == nil,!engine.dlna.active else { return }
                engine.pause()
            }
    }
    @ViewBuilder private func row(_ song:DetailMusicPolicy.Song) -> some View {
        let line = DetailMusicLine(title:song.title,artist:song.artist,
            cover:song.cover.or(covers[song.music] ?? ""),compact:false,chevron:false)
        if !song.music.isEmpty {
            NavigationLink { detail(song) } label: { line }
        } else if let url = song.link {
            Link(destination:url) { line }
        } else { line }
    }

    private var list:some View {
        List {
            if loading {
                ProgressView("加载视频配乐")
            } else if songs.isEmpty {
                if failed { Empty("配乐暂时不可用","music.note",retry:retry) }
                else { Empty("视频未标记配乐","music.note") }
            } else {
                ForEach(Array(songs.enumerated()),id:\.offset) { _,song in row(song) }
            }
        }
        .listStyle(.plain)
        .navigationTitle(songs.isEmpty ? "视频配乐" : "发现音乐（\(songs.count)）")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:songs) {
            for music in DetailMusicPolicy.missingCovers(songs) {
                guard !Task.isCancelled,current else { return }
                if covers[music] != nil { continue }
                let fields = ["music_id":music,"relation_from":"bgm_page"]
                guard let data = try? await Service.shared.scopedRequest(.getBgmDetail,fields,
                    scope:request.scope,signed:true),!Task.isCancelled,current,
                    let url = data["mv_cover"].text.trimmed.secureURL else { continue }
                covers[music] = url.absoluteString
            }
        }
    }

    var body:some View {
        NavigationStack {
            Group {
                if let direct { detail(direct) }
                else { list }
            }
            .destinations()
            .toolbar { Button("完成") { dismiss() } }
        }
        .presentationDragIndicator(.visible)
        .onChange(of:current) { if !current { dismiss() } }
    }
}
