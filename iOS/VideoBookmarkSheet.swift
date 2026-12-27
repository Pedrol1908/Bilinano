// GPL-3.0 · Native presentation of the MIT video-bookmarks.bpx.js cookbook.
import SwiftUI

struct VideoBookmarkSettings:View {
    @AppStorage("bookmarks.enabled") private var enabled = false
    @AppStorage("bookmarks.tag") private var tag = "重点"
    @AppStorage("bookmarks.links") private var links = true
    var body:some View {
        Form {
            Section {
                Toggle("视频书签与笔记",isOn:$enabled)
                Picker("默认分类",selection:$tag) {
                    ForEach(VideoBookmarkPolicy.tags,id:\.self) { Text($0).tag($0) }
                }
                Toggle("复制 Markdown 时包含跳转链接",isOn:$links)
            } footer: {
                Text("在普通视频的更多菜单里记下当前时间点，从简介打开书签。相距两秒以内的快速标记会更新时间，保留原有分类和笔记。")
            }
            Section {
                Text("每个视频最多 50 条。按 BV 号归档，同一视频各分 P 共用一组书签。最近列表显示 60 个视频。")
                Text("按主账号保存在本机，游客单独保存。无痕模式下不读写。关闭此开关不会删除内容。可选同步在书签页中单独确认。")
            }
        }.navigationTitle("视频书签与笔记")
    }
}

@MainActor enum BookmarkAccess {
    typealias Visit = VideoSummaryPolicy.Visit
    typealias Record = VideoBookmarkPolicy.Record
    static func available(_ visit:Visit,engine:Transport,library:Library) -> Bool {
        library.ready && !library.showLogin && !library.privacy.locked &&
            library.activeVideo === engine && !engine.live && !engine.offline && engine.detailConfirmed &&
            visit.owns(engine.source,seat:engine.seat.detail,scope:library.historyScope,loggedIn:library.account?.id)
    }
    static func prepare(_ visit:Visit,engine:Transport,from before:Record?) -> Record {
        let item = visit.item
        let page = VideoSummaryPolicy.Part(item.cid,in:engine.parts.map(\.id)).index + 1
        let link = "https://www.bilibili.com/video/" + item.bv + (page > 1 ? "?p=\(page)" : "")
        var record = before ?? Record(bvid:item.bv)
        record.refresh(title:item.title,ownerName:item.name,url:link)
        return record
    }
    static func mark(_ visit:Visit,engine:Transport,library:Library,tag:String) throws -> String {
        guard available(visit,engine:engine,library:library),!engine.storySwitching,engine.ready,
              let ms = Int(exactly:(engine.surfaceClock * 1000).rounded(.down)),ms >= 0 else {
            throw Failure("当前无法获取视频位置。")
        }
        let snapshot = try VideoBookmarkStore.read(visit.item.bv,scope:visit.scope,library:library)
        var record = prepare(visit,engine:engine,from:snapshot.record)
        let message = try record.quick(positionMS:ms,tag:tag)
        try VideoBookmarkStore.save(record,expected:snapshot.revision,scope:visit.scope,library:library)
        return message
    }
}

struct VideoBookmarkSheet:View {
    typealias P = VideoBookmarkPolicy
    let visit:VideoSummaryPolicy.Visit
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("bookmarks.enabled") private var enabled = false
    @AppStorage("bookmarks.tag") private var tag = "重点"
    @AppStorage("bookmarks.links") private var links = true
    @AppStorage("privateMode") private var privacy = false
    @State private var snapshot:VideoBookmarkStore.Snapshot?
    @State private var failure:String?
    @State private var status:String?
    @State private var confirmClear = false
    @State private var sheet:Panel?
    private enum Panel:Identifiable {
        case edit(BookmarkDraft)
        case index
        case sync(Data,UUID)
        var id:String {
            switch self {
            case .edit(let draft):return draft.id.uuidString
            case .index:return "index"
            case .sync(_,let id):return id.uuidString
            }
        }
    }
    private var current:Bool {
        enabled && !privacy && BookmarkAccess.available(visit,engine:engine,library:library)
    }
    private func read() {
        guard current else { return }
        do {
            let page = try VideoBookmarkStore.read(visit.item.bv,scope:visit.scope,library:library)
            if let snapshot,snapshot.revision != page.revision {
                confirmClear = false
                if case .sync = sheet { sheet = nil }
                status = "书签已在其他页面更新。"
            }
            snapshot = page
            failure = nil
        } catch {
            failure = error.localizedDescription
            snapshot = nil
        }
    }
    private func store(_ record:P.Record,expected:UUID?) throws {
        guard current,phase == .active else { throw Failure("当前书签页不可用。") }
        snapshot = try VideoBookmarkStore.save(record,expected:expected,scope:visit.scope,library:library)
        failure = nil
    }
    private func draft(_ item:P.Item? = nil) {
        guard current,phase == .active,let snapshot else { return }
        let now = max(0,Int(exactly:engine.surfaceClock.rounded(.down)) ?? 0)
        sheet = .edit(BookmarkDraft(revision:snapshot.revision,item:item,
            time:P.format(item?.timeSec ?? now),tag:item?.tag ?? tag,note:item?.note ?? ""))
    }
    private func submit(_ draft:BookmarkDraft,remove:Bool) throws {
        guard let snapshot,draft.revision == snapshot.revision else {
            throw Failure("书签已在其他页面修改。请复制草稿，重新打开后再保存。")
        }
        var record = BookmarkAccess.prepare(visit,engine:engine,from:snapshot.record)
        if let old = draft.item {
            if remove {
                guard record.remove(id:old.id) else { throw P.Issue.missing }
            } else {
                try record.edit(id:old.id,time:draft.time,tag:draft.tag,note:draft.note)
            }
        } else {
            try record.add(time:draft.time,tag:draft.tag,note:draft.note)
        }
        try store(record,expected:draft.revision)
        status = remove ? "已删除书签。" : "已保存书签。"
        sheet = nil
    }
    private func clear() {
        guard let snapshot,var record = snapshot.record else { return }
        record.clear()
        do {
            try store(record,expected:snapshot.revision)
            status = "已清空本视频书签。"
        } catch { status = error.localizedDescription }
    }
    private func copy(_ content:String) {
        guard current,phase == .active else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text":content]],options:[.localOnly:true])
        status = "已复制 Markdown。"
    }
    private func jump(_ time:Int,route:UUID?) {
        guard current,phase == .active,!engine.controlsLocked,!engine.storySwitching,
              engine.storyPrompt == nil,engine.surfaceSeekable,route == engine.dlna.sessionID,
              let target = VideoSummaryPolicy.target(time,duration:engine.surfaceDuration) else {
            status = "此时间点无法在当前分 P 播放。"
            return
        }
        engine.surfaceSeek(target,session:route)
        dismiss()
    }
    private func row(_ item:P.Item,record:P.Record) -> some View {
        let route = engine.dlna.sessionID
        return HStack(alignment:.top,spacing:12) {
            Button { jump(item.timeSec,route:route) } label: {
                Label(P.format(item.timeSec),systemImage:"play.circle.fill").font(.subheadline.monospacedDigit())
            }.buttonStyle(.borderless)
            Button { draft(item) } label: {
                VStack(alignment:.leading,spacing:5) {
                    Text(item.tag).font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    Text(verbatim:item.note).foregroundStyle(.primary).multilineTextAlignment(.leading)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("编辑",systemImage:"pencil") { draft(item) }
                Button("复制此条",systemImage:"doc.on.doc") { copy(record.markdown(item,includeURL:links)) }
            } label: { Image(systemName:"ellipsis.circle").padding(.vertical,4) }.accessibilityLabel("书签操作")
        }
    }
    @ViewBuilder private var content:some View {
        Section {
            Text(verbatim:visit.item.title).font(.headline)
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            Button("添加书签与笔记",systemImage:"bookmark.badge.plus") { draft() }
                .disabled(snapshot == nil || (snapshot?.record?.items.count ?? 0) >= P.maxItems)
        } footer: { Text("同一 BV 号的不同分 P 共用书签。点击时间点在当前分 P 跳转。") }
        if let failure {
            Text(failure)
            Button("重试") { read() }
        } else if let snapshot {
            if let record = snapshot.record,!record.items.isEmpty {
                Section("本视频 · \(record.items.count) / \(P.maxItems)") {
                    ForEach(record.items) { row($0,record:record) }
                }
                Section {
                    Button("复制 Markdown",systemImage:"doc.on.doc") { copy(record.markdown(includeURL:links)) }
                    Button("同步到 Webhook",systemImage:"square.and.arrow.up") {
                        guard current,let revision = snapshot.revision else { return }
                        do { sheet = .sync(try record.webhook(includeURL:links),revision) }
                        catch { status = error.localizedDescription }
                    }
                    Button("清空本视频书签",role:.destructive) { confirmClear = true }
                }
            } else {
                ContentUnavailableView("还没有书签",systemImage:"bookmark",
                    description:Text("播放时可从更多菜单直接标记当前时间点。"))
            }
            Button("全部视频书签（\(snapshot.index.count)）",systemImage:"books.vertical") { sheet = .index }
        } else { ProgressView() }
    }
    @ViewBuilder private func panel(_ value:Panel) -> some View {
        if current {
            switch value {
            case .edit(let item):
                BookmarkEditor(initial:item,submit:submit)
            case .index:
                BookmarkIndex(scope:visit.scope,rows:snapshot?.index ?? [],links:links,current:{ current })
            case .sync(let payload,let revision):
                VideoBookmarkSync(scope:visit.scope,payload:payload,current:{
                    current && snapshot?.revision == revision
                })
            }
        }
    }
    var body:some View {
        NavigationStack {
            List { if current { content } }
                .navigationTitle("书签笔记")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .sheet(item:$sheet) { panel($0) }
        .confirmationDialog("清空该视频所有分 P 的书签？",isPresented:$confirmClear,titleVisibility:.visible) {
            Button("确认清空",role:.destructive) { clear() }
        }
        .onChange(of:current,initial:true) {
            if current { read() }
            else { sheet = nil; snapshot = nil; dismiss() }
        }
        .onReceive(NotificationCenter.default.publisher(for:VideoBookmarkStore.changed)) { change in
            if (change.object as? NSNumber)?.intValue == visit.scope.primary { read() }
        }
    }
}

private struct BookmarkDraft:Identifiable {
    let id = UUID()
    let revision:UUID?
    let item:VideoBookmarkPolicy.Item?
    var time,tag,note:String
}

private struct BookmarkEditor:View {
    typealias Policy = VideoBookmarkPolicy
    @State private var draft:BookmarkDraft
    @State private var failure:String?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss
    private let submit:@MainActor (BookmarkDraft,Bool) throws -> Void
    init(initial:BookmarkDraft,submit:@escaping @MainActor (BookmarkDraft,Bool) throws -> Void) {
        _draft = State(initialValue:initial)
        self.submit = submit
    }
    private func commit(_ remove:Bool) {
        do { try submit(draft,remove) } catch { failure = error.localizedDescription }
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    TextField("时间点",text:$draft.time)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker("分类",selection:$draft.tag) {
                        ForEach(Policy.tags,id:\.self) { Text($0).tag($0) }
                    }
                } footer: { Text("可输入 01:25、1:02:10、1 分 25 秒或纯秒数 85。留空记为 00:00。") }
                Section {
                    TextField("记下这一段的要点",text:Binding(get:{ draft.note },set:{
                        draft.note = Policy.limited($0)
                    }),axis:.vertical).lineLimit(4...12)
                } footer: { Text("\(draft.note.utf16.count) / \(Policy.maxNote)") }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                    Button("复制草稿") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text":draft.note]],options:[.localOnly:true])
                    }
                }
                if draft.item != nil {
                    Button("删除此条",role:.destructive) { removing = true }
                }
            }
            .navigationTitle(draft.item == nil ? "添加书签" : "编辑书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { commit(false) }.disabled(draft.note.trimmed.isEmpty)
                }
            }
            .confirmationDialog("删除这条书签和笔记？",isPresented:$removing,titleVisibility:.visible) {
                Button("删除",role:.destructive) { commit(true) }
            }
        }.presentationDetents([.large])
    }
}

private struct BookmarkIndex:View {
    typealias P = VideoBookmarkPolicy
    let scope:HistoryScope
    let rows:[P.IndexEntry]
    let links:Bool
    let current:@MainActor () -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var selected:P.Record?
    @State private var copied = false
    @State private var failure:String?
    private func open(_ item:P.IndexEntry) {
        guard current() else { return }
        do {
            let stored = try VideoBookmarkStore.read(item.bvid,scope:scope,library:library)
            guard let record = stored.record else { throw P.Issue.missing }
            copied = false
            selected = record
        } catch { failure = error.localizedDescription }
    }
    var body:some View {
        NavigationStack {
            List {
                if current() {
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                    if let record = selected {
                        Section {
                            Text(verbatim:record.title).font(.headline)
                            LabeledContent("BV 号",value:record.bvid)
                            LabeledContent("UP 主",value:record.ownerName.or("未知"))
                            LabeledContent("书签数",value:String(record.items.count))
                        }
                        Text(verbatim:record.markdown(includeURL:links)).textSelection(.enabled)
                        Button(copied ? "已复制" : "复制 Markdown") {
                            guard current() else { return }
                            UIPasteboard.general.setItems([["public.utf8-plain-text":record.markdown(includeURL:links)]],
                                                          options:[.localOnly:true])
                            copied = true
                        }
                    } else if rows.isEmpty {
                        ContentUnavailableView("还没有书签",systemImage:"bookmark")
                    } else {
                        Section("最近 \(rows.count) 个视频") {
                            ForEach(rows) { row in
                                Button { open(row) } label: {
                                    HStack {
                                        VStack(alignment:.leading) {
                                            Text(verbatim:row.title).lineLimit(2)
                                            Text(verbatim:row.ownerName).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(row.count) 条").font(.caption)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(selected == nil ? "全部视频书签" : "书签详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selected != nil {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("返回列表",systemImage:"chevron.left") { selected = nil }
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
            }
            .onReceive(NotificationCenter.default.publisher(for:VideoBookmarkStore.changed)) { event in
                if (event.object as? NSNumber)?.intValue == scope.primary { selected = nil }
            }
        }
    }
}
