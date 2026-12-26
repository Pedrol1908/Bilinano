// GPL-3.0 · TabletOwnerUploadsPane, TabletVideoLayout.TabletCollectionPane.
import SwiftUI

struct TabletContentPane:View {
    typealias Policy = TabletContentPolicy
    let tab:Policy.Tab
    let engine:Transport
    let current:Media
    let seat:UUID
    let scope:HistoryScope
    let enabled:Bool
    @Binding var uploads:Policy.Uploads
    let open:(Media) -> Void

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var requested:Policy.Request?
    private var available:Bool {
        enabled && phase == .active && library.activeVideo === engine &&
            engine.seat.detail == seat && engine.source?.key == current.key && engine.source?.mid == current.mid &&
            !engine.offline && !engine.live && !engine.inPictureInPicture && !engine.requestingPicture &&
            !library.privacy.locked && !library.showLogin && scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private var uploadKey:Policy.Owner? {
        guard available,tab == .uploads,current.mid > 0 else { return nil }
        return .init(mid:current.mid,scope:scope)
    }
    private func load(retry:Bool = false) {
        guard let key = uploadKey,requested == nil else { return }
        requested = uploads.start(key,retry:retry)
    }
    private func stop() {
        if let requested { uploads.cancel(requested) }
        requested = nil
    }
    private func fetch(_ request:Policy.Request) async {
        guard request == requested,request.owner == uploadKey,request == uploads.pending else { return }
        let reply = try? await Service.shared.scopedRequest(.getSpaceVideos,request.fields,
                                                             scope:request.owner.scope,signed:true)
        guard requested == request else { return }
        guard !Task.isCancelled,request.owner == uploadKey else { stop(); return }
        uploads.receive(reply,request:request)
        requested = nil
    }
    private func header(_ title:String,count:Int?) -> some View {
        HStack {
            Text(verbatim:title).font(.headline).lineLimit(2)
            Spacer(minLength:4)
            if let count { Text("共 \(count) 个").font(.caption).foregroundStyle(.secondary) }
        }.frame(minHeight:32)
    }
    private func row(_ video:Media,title:String,description:String,current:Bool,select:@escaping () -> Void) -> some View {
        Button(action:select) {
            HStack(spacing:10) {
                Cover(video.cover).aspectRatio(16/9,contentMode:.fit).frame(width:112,height:63)
                    .clipShape(RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:title).font(.subheadline.weight(.medium)).lineLimit(2)
                        .foregroundStyle(current ? Color.accentColor : Color.primary)
                    if current {
                        Label("正在播放",systemImage:"waveform").foregroundStyle(Color.accentColor).font(.caption)
                    } else {
                        Text(verbatim:description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            .padding(10)
            .background(current ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.07),
                        in:RoundedRectangle(cornerRadius:12))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(current || !available)
    }
    private func stats(_ video:Media) -> String {
        "\(Format.count(video.views)) 播放 · \(Format.count(video.danmaku)) 弹幕"
    }
    @ViewBuilder private var ownerPosts:some View {
        if let key = uploadKey,uploads.owner == key {
            header(current.name.trimmed.or("UP 主") + " 的投稿",count:uploads.total)
            ForEach(uploads.rows,id:\.bv) { video in
                row(video,title:video.title,description:stats(video),current:video.bv == current.bv) {
                    guard available,uploadKey == key,video.mid == key.mid,
                          uploads.owner == key,uploads.rows.contains(where:{ $0.bv == video.bv }) else { return }
                    open(video)
                }
            }
            if uploads.failed {
                Button("加载投稿失败，重试") { load(retry:true) }.frame(maxWidth:.infinity,minHeight:44)
            } else if uploads.pending != nil {
                ProgressView("加载投稿").frame(maxWidth:.infinity,minHeight:44)
            } else if let page = uploads.next {
                Button("加载更多投稿") { load() }.frame(maxWidth:.infinity,minHeight:44)
                    .onScrollVisibilityChange(threshold:0.1) { visible in
                        if visible,uploads.next == page,uploadKey == key { load() }
                    }.id(page)
            } else if uploads.rows.isEmpty {
                Text("暂无投稿").foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var series:some View {
        let guide = engine.episodeGuide
        let groups = guide.groups.filter { $0.id >= 0 }
        let selected = guide.current(current,collection:true)
        header(guide.title.trimmed.or("合集"),count:groups.reduce(0) { $0+$1.rows.count })
        ForEach(groups) { group in
            if groups.count > 1,!group.name.isEmpty { Text(verbatim:group.name).font(.subheadline.bold()) }
            ForEach(group.rows) { part in
                let playing = part.id == selected?.id
                row(part.item,title:part.title,description:part.access.or(stats(part.item)),current:playing) {
                    guard available,guide.collectionID == engine.episodeGuide.collectionID,!playing else { return }
                    engine.selectEpisode(part)
                }
            }
        }
    }
    @ViewBuilder private var queue:some View {
        let external = !engine.playlist.isEmpty
        let buttons = external ? engine.playlist : engine.upcoming.lineup
        let revision = engine.upcoming.revision
        let selected = EpisodeGuide.playbackIndex(of:current,in:buttons,external:external)
        header(engine.watchLater ? "稍后再看" : "播放队列",count:buttons.count)
        ForEach(Array(buttons.enumerated()),id:\.offset) { index,video in
            row(video,title:video.title,description:stats(video),current:index == selected) {
                guard available,engine.ready,!engine.busy,!engine.controlsLocked,
                      !engine.usingProjection,!engine.dlna.active,!engine.dlna.busy,
                      !engine.storySwitching,engine.storyPrompt == nil else { return }
                if external {
                    guard engine.playlist.indices.contains(index),engine.playlist[index] == video,
                          video.kind == .video,video.episodeRestriction == nil else { return }
                    engine.start(video,library:library,jump:0,part:video.cid > 0 ? video.cid : nil,continuing:true)
                } else if engine.upcoming.revision == revision {
                    engine.playFromDrawer(video,previous:engine.upcoming.previous?.key == video.key)
                }
            }
        }
    }
    var body:some View {
        LazyVStack(alignment:.leading,spacing:8) {
            switch tab {
            case .uploads: ownerPosts
            case .collection: series
            case .queue: queue
            }
        }
        .padding(12)
        .onChange(of:uploadKey,initial:true) { _,new in
            stop()
            guard let new else { return }
            if uploads.owner != new || (uploads.rows.isEmpty && !uploads.failed && uploads.next != nil) { load() }
        }
        .task(id:requested?.token) { [job = requested] in
            if let job { await fetch(job) }
        }
        .onDisappear { stop() }
    }
}
