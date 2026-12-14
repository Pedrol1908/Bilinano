// GPL-3.0 · StoryScreen and StoryRepository.
import SwiftUI
import AVKit

struct StoryFeed: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var rows: [Media] = []
    @State private var selected: String?
    @State private var page = 1
    @State private var busy = false
    @State private var ended = false
    @State private var message: String?
    @State private var player = Transport()
    @State private var visible = false
    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                ForEach(rows) { row in
                    ZStack(alignment:.bottomLeading) {
                        Color.black
                        if selected == row.id {
                            NativePlayer(engine:player,landscape:false)
                            if player.busy || player.buffering {
                                ProgressView().tint(.white).frame(maxWidth:.infinity,maxHeight:.infinity).allowsHitTesting(false)
                            }
                        } else { Cover(row.cover) }
                        VStack(alignment:.leading,spacing:9) {
                            if selected == row.id,!player.inFullScreen { MissingSoundMenu(engine:player) }
                            Text(row.name).font(.headline)
                            Text(row.title).lineLimit(2)
                            if selected == row.id,let error = player.error {
                                Text(error).font(.caption)
                                HStack {
                                    Button("重新播放") { player.retry() }
                                    if player.canTryMP4 { Button("兼容播放") { player.switchToMP4() } }
                                    if player.compatible { Button("恢复原线路") { player.returnFromMP4() } }
                                }.buttonStyle(.bordered)
                            }
                            HStack {
                                NavigationLink("详情和评论",value:row).buttonStyle(.borderedProminent)
                                Spacer()
                                Menu {
                                    if selected == row.id {
                                        if player.compatible { Button("恢复原线路") { player.returnFromMP4() } }
                                        else {
                                            TrackControls(engine:player)
                                            if player.canTryMP4 { Button("兼容播放 · 公开 MP4") { player.switchToMP4() } }
                                        }
                                    }
                                    VideoMenu(item:row)
                                } label: { Image(systemName:"ellipsis.circle").font(.title2) }
                            }
                        }.padding().foregroundStyle(.white)
                            .background(LinearGradient(colors:[.clear,.black.opacity(0.82)],startPoint:.top,endPoint:.bottom))
                            .padding(.bottom,50)
                    }.containerRelativeFrame(.vertical).id(row.id)
                }
            }.scrollTargetLayout()
        }
        .scrollPosition(id:$selected)
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden).background(.black)
        .navigationTitle("竖屏视频").navigationBarTitleDisplayMode(.inline).toolbar(.hidden,for:.tabBar)
        .overlay {
            if rows.isEmpty {
                if busy { ProgressView().tint(.white) }
                else { Empty(message ?? "暂无竖屏视频") { Task { await next() } }.foregroundStyle(.white) }
            }
        }
        .task { if rows.isEmpty { await next() } }
        .onAppear { visible = true; play() }
        .onDisappear {
            if !player.inFullScreen { visible = false; player.stop() }
        }
        .onChange(of:phase) { play() }
        .onChange(of:library.historyScope) { player.stop(); play() }
        .onChange(of:selected) {
            play()
            if rows.suffix(3).contains(where:{ $0.id == selected }) { Task { await next() } }
        }
    }
    private func play() {
        guard visible, phase == .active,let row = rows.first(where:{ $0.id == selected }) else { player.pause(); return }
        if player.original?.id != row.id { player.start(row,library:library) }
        else if player.ready { player.play() }
    }
    private func next() async {
        guard !busy && !ended else { return }
        busy = true; defer { busy = false }
        do {
            let params = ["display_id":String(page),"fnval":"4048","fnver":"0","force_host":"0","fourk":"1","qn":"32","ps":"20","aid":"0","bvid":""]
            let data = try await Service.shared.request(.getStoryFeed,params)
            let more = data["items"].list.filter { $0["goto"].text == "av" || $0["goto"].text.isEmpty }.compactMap { Media($0) }
            let count = rows.count
            rows = (rows+more).distinct()
            ended = count > 0 && rows.count == count
            if selected == nil { selected = rows.first?.id }
            page += 1
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}
