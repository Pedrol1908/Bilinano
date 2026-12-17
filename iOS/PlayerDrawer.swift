// GPL-3.0 · PlayerUpNextAndDrawerOverlays and PlaylistManager
import SwiftUI

struct DrawerActions:View {
    let engine:Transport
    let item:Media
    var body:some View {
        let queue = engine.upcoming.items
        let index = queue.firstIndex { $0.bv == item.bv }
        Menu {
            if index != 0 {
                Button { engine.putInDrawer(item,first:true) } label: {
                    Label("下一条播放",systemImage:"text.line.first.and.arrowtriangle.forward")
                }
            }
            if let index {
                if index > 0 {
                    Button("上移") { move(-1) }
                }
                if index+1 < queue.count {
                    Button("下移") { move(1) }
                }
                Button(role:.destructive) { engine.upcoming.remove(item.bv) } label: {
                    Label("移出待播队列",systemImage:"minus.circle")
                }
            } else {
                Button { engine.putInDrawer(item,first:false) } label: {
                    Label("加入待播队列",systemImage:"text.append")
                }
            }
        } label: {
            Image(systemName:index == nil ? "ellipsis" : "checkmark.circle.fill")
                .font(.body.weight(.semibold)).frame(width:34,height:42).contentShape(Rectangle())
        }
        .accessibilityLabel(index == nil ? "加入待播队列" : "编辑待播队列")
    }
    private func move(_ offset:Int) {
        guard let index = engine.upcoming.items.firstIndex(where:{ $0.bv == item.bv }) else { return }
        engine.upcoming.move(index,to:index+offset)
    }
}

struct PlayerDrawer:View {
    let engine:Transport
    @Binding var open:Bool
    @State private var selected = 0
    private var related:[Media] {
        guard engine.canShowDrawer,let source = engine.source else { return [] }
        return engine.recommendations.filter { VideoUpNext.valid($0,current:source.bv) }
    }
    private var queue:[Media] { engine.canShowDrawer ? engine.upcoming.items : [] }
    private var tabs:[Int] {
        var result = [Int]()
        if engine.canShowDrawer { result += [0,1] }
        if !engine.chapters.isEmpty { result.append(2) }
        return result
    }
    private var current:Int { tabs.contains(selected) ? selected : (tabs.first ?? 2) }
    var body:some View {
        GeometryReader { geo in
            ZStack(alignment:.trailing) {
                Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { open = false }
                VStack(spacing:0) {
                    HStack(spacing:14) {
                        ForEach(tabs,id:\.self) { tab in
                            Button { selected = tab } label: {
                                Text(["相关推荐","待播 \(queue.count)","章节 \(engine.chapters.count)"][tab])
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .font(.subheadline.weight(.semibold)).frame(height:44)
                                    .foregroundStyle(current == tab ? Color.white : .white.opacity(0.55))
                                    .overlay(alignment:.bottom) {
                                        if tab == current { Capsule().fill(.tint).frame(width:24,height:3) }
                                    }
                            }.accessibilityAddTraits(tab == current ? .isSelected : [])
                        }
                        Spacer(minLength:0)
                        Button { open = false } label: {
                            Image(systemName:"xmark.circle.fill").font(.title3).frame(width:36,height:44)
                        }.accessibilityLabel("关闭播放面板")
                    }.padding(.horizontal,16)
                    Divider().overlay(.white.opacity(0.14))
                    if current == 2 { chapterList }
                    else { videos(current == 1 ? queue : related) }
                }
                .foregroundStyle(.white).buttonStyle(.plain)
                .frame(width:min(392,geo.size.width),height:geo.size.height)
                .background(.black.opacity(0.83))
                .background(.ultraThinMaterial)
                .colorScheme(.dark)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { open = false }
            }
        }.onAppear { selected = !related.isEmpty ? 0 : !queue.isEmpty ? 1 : (tabs.last ?? 0) }
    }
    private var chapterList:some View {
        let active = Chapter.at(engine.clock,in:engine.chapters)?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:6) {
                    ForEach(engine.chapters) { chapter in
                        let playing = chapter.id == active
                        Button {
                            engine.jumpChapter(chapter)
                            open = false
                        } label: {
                            HStack(spacing:12) {
                                if !engine.offline,!chapter.image.isEmpty {
                                    Cover(chapter.image).frame(width:84,height:48).clipShape(.rect(cornerRadius:7))
                                } else {
                                    Image(systemName:playing ? "waveform" : "play.fill")
                                        .foregroundStyle(playing ? Color.accentColor : .secondary)
                                        .frame(width:30,height:40)
                                }
                                VStack(alignment:.leading,spacing:6) {
                                    Text(chapter.text).font(.subheadline.bold()).lineLimit(2)
                                    Text(Format.clock(Int(chapter.start)) + " – " + Format.clock(Int(chapter.end)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if playing { Text("正在看").font(.caption.bold()).foregroundStyle(.tint) }
                            }
                            .padding(10).contentShape(Rectangle())
                            .background(playing ? Color.accentColor.opacity(0.17) : .clear,in:.rect(cornerRadius:12))
                        }.id(chapter.id).accessibilityIdentifier("drawer-chapter-\(Int(chapter.start))")
                    }
                }.padding(10)
            }.onAppear { if let active { proxy.scrollTo(active,anchor:.center) } }
        }
    }
    private func videos(_ rows:[Media]) -> some View {
        ScrollView {
            LazyVStack(spacing:12) {
                if rows.isEmpty {
                    Text(current == 1 ? "可从相关推荐加入待播视频" : "暂无相关推荐")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.top,40)
                }
                ForEach(rows,id:\.key) { video in
                    HStack(spacing:4) {
                        Button {
                            open = false
                            engine.playFromDrawer(video)
                        } label: {
                            HStack(spacing:10) {
                                Cover(video.cover).frame(width:102,height:62).clipShape(.rect(cornerRadius:8))
                                    .overlay(alignment:.bottomTrailing) {
                                        if video.duration > 0 {
                                            Text(Format.clock(video.duration)).font(.caption2.monospacedDigit())
                                                .padding(3).background(.black.opacity(0.68),in:.rect(cornerRadius:4)).padding(3)
                                        }
                                    }
                                VStack(alignment:.leading,spacing:6) {
                                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                    Text(video.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }.contentShape(Rectangle())
                        }
                        DrawerActions(engine:engine,item:video)
                    }
                }
                if current == 1 && !rows.isEmpty {
                    Button("清空待播队列",role:.destructive) { engine.upcoming = VideoUpNext() }
                        .font(.footnote).padding(.vertical,10)
                }
            }.padding(14)
        }.id(current)
    }
}
