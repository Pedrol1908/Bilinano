// GPL-3.0 · AudioModeMusicPlayer, MusicPlayerContent and PlaylistManager.
import SwiftUI

struct ListenInsertNextButton:View {
    let item:Media
    @Environment(Library.self) private var library
    var body:some View {
        if !library.temporaryListening,library.listener.original != nil,
           item.kind == .video,!item.bv.isEmpty,!library.privacy.locked {
            let visit = library.listenVisit
            if visit.selected != nil,visit.current != item.key {
                Button {
                    guard !library.privacy.locked else { return }
                    library.editListenQueue(.insertNext(item),visit:visit)
                } label: {
                    Label("听视频下一首",systemImage:"text.insert")
                }
            }
        }
    }
}

struct ListenQueueSection:View {
    @Environment(Library.self) private var library
    @State private var clearing:ListenQueuePolicy.Visit?
    @Environment(\.editMode) private var editMode
    private var editing:Bool { editMode?.wrappedValue.isEditing == true }

    private func title(_ visit:ListenQueuePolicy.Visit) -> String {
        let name:String
        switch visit.source {
        case .offline:name = "离线收听"
        case .watchLater:name = "稍后再看"
        case .library:name = "播放队列"
        }
        return "\(name) · \(visit.keys.count) 项"
    }
    @ViewBuilder private func actions(_ key:String,index:Int,visit:ListenQueuePolicy.Visit) -> some View {
        if visit.selected != nil,key != visit.current {
            Button("下一首播放",systemImage:"text.insert") {
                library.editListenQueue(.next(key),visit:visit)
            }
        }
        if index > 0 {
            Button("上移",systemImage:"arrow.up") { library.editListenQueue(.move(key,index-1),visit:visit) }
        }
        if index+1 < visit.keys.count {
            Button("下移",systemImage:"arrow.down") { library.editListenQueue(.move(key,index+1),visit:visit) }
        }
        if key != visit.current {
            Button("从队列移除",systemImage:"minus.circle",role:.destructive) {
                library.editListenQueue(.remove(key),visit:visit)
            }
        }
    }
    private func row(_ item:Media,index:Int,visit:ListenQueuePolicy.Visit) -> some View {
        HStack {
            Button {
                if !editing { library.selectListenRow(item.key,visit:visit) }
            } label: {
                HStack(spacing:10) {
                    Cover(item.cover).frame(width:70,height:45).clipShape(.rect(cornerRadius:6))
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.title).font(.subheadline).lineLimit(2)
                        if item.key == visit.current {
                            Label("当前曲目",systemImage:"waveform").font(.caption).foregroundStyle(.tint)
                        } else if item.key == visit.pending {
                            Label("下一首",systemImage:"forward.end").font(.caption).foregroundStyle(.tint)
                        }
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if visit.editable && !editing && (visit.keys.count > 1 || item.key != visit.current) {
                Menu { actions(item.key,index:index,visit:visit) } label: {
                    Image(systemName:"ellipsis").frame(width:44,height:44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("队列操作，\(item.title)")
            }
        }
        .swipeActions(allowsFullSwipe:false) {
            if visit.editable && item.key != visit.current {
                Button("移除",role:.destructive) { library.editListenQueue(.remove(item.key),visit:visit) }
                if visit.selected != nil {
                    Button("下一首") { library.editListenQueue(.next(item.key),visit:visit) }.tint(.accentColor)
                }
            }
        }
        .moveDisabled(!visit.editable)
    }
    var body:some View {
        let visit = library.listenVisit
        let entries = Array(library.queue.enumerated())
        Section {
            if entries.isEmpty { Empty("长按视频卡片，选择「加入听视频」","headphones") }
            ForEach(entries,id:\.element.key) { index,item in
                row(item,index:index,visit:visit)
            }
            .onMove { offsets,gap in
                guard visit.editable,let (from,to) = ListenQueuePolicy.drop(offsets,at:gap,count:entries.count) else { return }
                library.editListenQueue(.move(entries[from].element.key,to),visit:visit)
            }
        } header: {
            HStack {
                Text(title(visit))
                Spacer()
                if visit.canClear && !editing {
                    Button("只留当前") { clearing = visit }.buttonStyle(.borderless)
                        .accessibilityIdentifier("listen-queue-keep-current")
                }
            }
        }
        .confirmationDialog("只保留当前曲目？",isPresented:Binding(get:{ clearing != nil },set:{ if !$0 { clearing = nil } }),
                            titleVisibility:.visible,presenting:clearing) { snapshot in
            Button("移除其他曲目",role:.destructive) { library.editListenQueue(.keepCurrent,visit:snapshot) }
            Button("取消",role:.cancel) {}
        } message: { _ in
            Text("只调整听视频播放队列，收藏夹和稍后再看列表不变。")
        }
        .onChange(of:visit) {
            if clearing != visit { clearing = nil }
            if !visit.editable || visit.keys.count < 2 { editMode?.wrappedValue = .inactive }
        }
    }
}
