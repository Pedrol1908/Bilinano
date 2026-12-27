// GPL-3.0 · Native presentation of the MIT video-bookmarks.bpx.js cookbook.
import SwiftUI

struct VideoBookmarkSettings:View {
    private typealias Authorization = VideoBookmarkPolicy.Authorization
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @AppStorage("bookmarks.enabled") private var enabled = false
    @AppStorage("bookmarks.tag") private var tag = "重点"
    @AppStorage("bookmarks.links") private var links = true
    private struct Configuration:Identifiable {
        let id = UUID()
        let scope:HistoryScope
    }
    @State private var configuration:Configuration?
    private func available(_ scope:HistoryScope) -> Bool {
        !privacy && library.ready && !library.privacy.locked && !library.showLogin &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    var body:some View {
        Form {
            Section {
                Toggle("视频书签与笔记",isOn:Binding(get:{ enabled },set:{ next in
                    guard next != Authorization.live.enabled else { return }
                    UserDefaults.standard.set(UUID().uuidString,forKey:Authorization.revisionKey)
                    enabled = next
                }))
                Picker("默认分类",selection:$tag) {
                    ForEach(VideoBookmarkPolicy.tags,id:\.self) { Text($0).tag($0) }
                }
                Toggle("复制 Markdown 时包含跳转链接",isOn:Binding(get:{ links },set:{ next in
                    guard next != (UserDefaults.standard.object(forKey:"bookmarks.links") as? Bool ?? true) else { return }
                    UserDefaults.standard.set(UUID().uuidString,forKey:Authorization.linksKey)
                    links = next
                }))
            } footer: {
                Text("在普通视频的更多菜单里记下当前时间点，从简介打开书签。相距两秒以内的快速标记会更新时间，保留原有分类和笔记。")
            }
            Section {
                Text("每个视频最多 50 条。按 BV 号归档，同一视频各分 P 共用一组书签。最近列表显示 60 个视频。")
                Text("按主账号保存在本机，游客单独保存。无痕模式下不读写。关闭此开关不会删除内容。可选同步在书签页中单独确认。")
            }
            Section {
                Button("自定义 Webhook 同步设置",systemImage:"lock.shield") {
                    let scope = library.historyScope
                    guard phase == .active,available(scope),configuration == nil else { return }
                    configuration = Configuration(scope:scope)
                }
                .disabled(phase != .active || !available(library.historyScope))
                .accessibilityIdentifier("bookmark-webhook-settings")
            } footer: {
                Text("即使没有书签或已关闭书签功能，也可以管理当前账号的接口和令牌。这里不会发送任何内容。")
            }
        }.navigationTitle("视频书签与笔记")
        .sheet(item:$configuration) { page in
            VideoBookmarkSync(scope:page.scope,payload:nil,current:{
                configuration?.id == page.id && available(page.scope)
            }).id(page.id)
        }
        .onChange(of:library.historyScope) { configuration = nil }
        .onChange(of:available(library.historyScope)) { if !available(library.historyScope) { configuration = nil } }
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
    static func point(_ visit:Visit,engine:Transport,library:Library) -> BpxPlaybackPoint? {
        guard available(visit,engine:engine,library:library),!engine.storySwitching,engine.storyPrompt == nil,
              engine.ready,!engine.busy,engine.error == nil,engine.pendingPartCID == nil,
              !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.dlna.busy,!engine.dlna.active || engine.surfaceSeekable else { return nil }
        return BpxPlaybackPoint(cid:visit.item.cid,parts:engine.parts.map(\.id),
                                clock:engine.surfaceClock,duration:engine.surfaceDuration)
    }
    static func mark(_ visit:Visit,engine:Transport,library:Library,tag:String) {
        let authorization = VideoBookmarkPolicy.Authorization.live
        guard authorization.enabled,let point = Self.point(visit,engine:engine,library:library),
              let playback = engine.videoNoteSession(for:visit.item) else {
            engine.showFeedback(.message("当前无法获取视频位置。","exclamationmark.circle"))
            return
        }
        // Freeze the tapped timestamp and part now, not after waiting for a
        // preceding save. The archive merges it with the latest saved notes.
        let context = prepare(visit,engine:engine,from:nil)
        let ms = point.milliseconds
        Task { @MainActor in
            let valid:@MainActor () -> Bool = {
                UIApplication.shared.applicationState == .active &&
                authorization.allows(.live) &&
                !UserDefaults.standard.bool(forKey:"privateMode") &&
                available(visit,engine:engine,library:library) && engine.ready &&
                !engine.storySwitching && engine.videoNoteSession(for:visit.item) == playback
            }
            do {
                let saved = try await VideoBookmarkStore.save(.quick(context,positionMS:ms,tag:tag),
                    scope:visit.scope,library:library,current:valid)
                if valid(),let message = saved.notice { engine.showFeedback(.message(message,"bookmark.fill")) }
            } catch is CancellationError { return }
            catch {
                if valid() { engine.showFeedback(.message(error.localizedDescription,"exclamationmark.circle")) }
            }
        }
    }
}

struct VideoBookmarkSheet:View {
    typealias P = VideoBookmarkPolicy
    let visit:VideoSummaryPolicy.Visit
    let engine:Transport
    let authorization:P.Authorization
    var playback:VideoNotePlayback.Session?
    @AppStorage(P.Authorization.revisionKey) private var authorizationRevision = ""
    @AppStorage(P.Authorization.linksKey) private var linksRevision = ""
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
    @State private var clearRequest:VideoBookmarkStore.Snapshot?
    @State private var loadTask:Task<Void,Never>?
    @State private var clearTask:Task<Void,Never>?
    @State private var sheet:Panel?
    @State private var closeAfterJump = false
    private enum Panel:Identifiable {
        case edit(BookmarkDraft)
        case index
        case sync(VideoBookmarkSyncPolicy.Selection)
        var id:String {
            switch self {
            case .edit(let draft):return draft.id.uuidString
            case .index:return "index"
            case .sync(let selection):return selection.id.uuidString
            }
        }
    }
    private var current:Bool {
        enabled && !privacy && authorization.revision == authorizationRevision && authorization.allows(.live) &&
            BookmarkAccess.available(visit,engine:engine,library:library) &&
            (playback == nil || engine.videoNoteSession(for:visit.item) == playback)
    }
    private func read() {
        guard current,phase == .active else { return }
        loadTask?.cancel()
        failure = nil
        loadTask = Task { @MainActor in
            defer { if !Task.isCancelled { loadTask = nil } }
            do {
                let page = try await VideoBookmarkStore.read(visit.item.bv,scope:visit.scope,library:library,
                    current:{ current && phase == .active })
                guard !Task.isCancelled,current,phase == .active else { return }
                if let snapshot,snapshot.revision != page.revision {
                    confirmClear = false
                    clearRequest = nil
                    if snapshot.edition !== page.edition {
                        if case .sync = sheet { sheet = nil }
                        status = "本视频书签已在其他页面更新。"
                    }
                }
                snapshot = page
            } catch is CancellationError { return }
            catch {
                guard current,!Task.isCancelled else { return }
                failure = error.localizedDescription
                snapshot = nil
            }
        }
    }
    private func store(_ record:P.Record,expected:UUID?,editor:String?,editing:P.Edition? = nil) async throws {
        guard current,phase == .active,snapshot != nil,snapshot?.revision == expected,
              editor == sheet?.id else { throw P.Issue.stale }
        let saved = try await VideoBookmarkStore.save(.replace(record,expected:expected),editing:editing,
            scope:visit.scope,library:library,current:{
                current && phase == .active && editor == sheet?.id
            })
        guard current,!Task.isCancelled else { throw CancellationError() }
        loadTask?.cancel()
        loadTask = nil
        snapshot = saved.snapshot
        failure = nil
    }
    private func draft(_ item:P.Item? = nil,revision:UUID? = nil) {
        guard current,phase == .active,let snapshot,sheet == nil,clearTask == nil else { return }
        guard VideoBookmarkStore.isCurrent(snapshot.edition,bvid:visit.item.bv,scope:visit.scope),
              item == nil || P.canOpen(item,in:snapshot.record,presented:revision,current:snapshot.edition.id) else {
            status = "该书签已更新，请重新选择。"
            read()
            return
        }
        let now = BookmarkAccess.point(visit,engine:engine,library:library)?.seconds
        sheet = .edit(BookmarkDraft(edition:snapshot.edition,item:item,route:engine.dlna.sessionID,
            time:(item?.timeSec ?? now).map { P.format($0) } ?? "",tag:item?.tag ?? tag,note:item?.note ?? ""))
    }
    private func submit(_ draft:BookmarkDraft,remove:Bool) async throws {
        guard let snapshot,VideoBookmarkStore.isCurrent(draft.edition,bvid:visit.item.bv,scope:visit.scope),
              P.canOpen(draft.item,in:snapshot.record,presented:draft.edition.id,current:snapshot.edition.id)
        else { throw P.Issue.stale }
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
        try await store(record,expected:snapshot.revision,editor:draft.id.uuidString,editing:draft.edition)
        status = remove ? "已删除书签。" : "已保存书签。"
        sheet = nil
    }
    private func clear(_ confirmed:VideoBookmarkStore.Snapshot) {
        guard current,phase == .active,clearTask == nil,let original = confirmed.record,
              snapshot?.record == original,confirmed.revision == snapshot?.revision else { return }
        clearRequest = nil
        clearTask = Task { @MainActor in
            defer { clearTask = nil }
            var record = original
            record.clear()
            do {
                try await store(record,expected:confirmed.revision,editor:nil)
                status = "已清空本视频书签。"
            } catch is CancellationError { return }
            catch { if current { status = error.localizedDescription; read() } }
        }
    }
    private func copy(_ content:String) {
        guard current,phase == .active else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text":content]],options:[.localOnly:true])
        status = "已复制 Markdown。"
    }
    private func perform(_ action:P.DetailAction,item:P.Item,edition:UUID,route:UUID?,editor:UUID? = nil) throws {
        guard current,phase == .active,clearTask == nil,sheet?.id == editor?.uuidString,
              let snapshot,let stored = snapshot.record,
              VideoBookmarkStore.isCurrent(snapshot.edition,bvid:visit.item.bv,scope:visit.scope)
        else { throw P.Issue.stale }
        // loadVideoRecord uses the current part's public URL even if the
        // most recent save for this BV happened on a different part.
        let record = BookmarkAccess.prepare(visit,engine:engine,from:stored)
        switch try P.detail(action,item:item,record:record,bvid:visit.item.bv,
                            presented:edition,current:snapshot.edition.id,links:links) {
        case .markdown(let text):
            copy(text)
        case .seek(let time):
            guard !engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
                  engine.surfaceSeekable,route == engine.dlna.sessionID,
                  let target = VideoSummaryPolicy.target(time,duration:engine.surfaceDuration)
            else { throw Failure("此时间点无法在当前分 P 播放。") }
            engine.surfaceSeek(target,session:route)
            if editor == nil { dismiss() }
            else {
                closeAfterJump = true
                sheet = nil
            }
        }
    }
    private func row(_ item:P.Item,revision:UUID) -> some View {
        let route = engine.dlna.sessionID
        func act(_ action:P.DetailAction) {
            do { try perform(action,item:item,edition:revision,route:route) }
            catch { status = error.localizedDescription }
        }
        return HStack(alignment:.top,spacing:12) {
            Button { act(.jump) } label: {
                Label(P.format(item.timeSec),systemImage:"play.circle.fill").font(.subheadline.monospacedDigit())
            }.buttonStyle(.borderless)
            Button { draft(item,revision:revision) } label: {
                VStack(alignment:.leading,spacing:5) {
                    Text(item.tag).font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    Text(verbatim:item.note).foregroundStyle(.primary).multilineTextAlignment(.leading)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("编辑",systemImage:"pencil") { draft(item,revision:revision) }
                Button("复制此条",systemImage:"doc.on.doc") { act(.copy) }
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
                    ForEach(record.items) { row($0,revision:snapshot.edition.id) }
                }
                Section {
                    Button("复制 Markdown",systemImage:"doc.on.doc") {
                        guard VideoBookmarkStore.isCurrent(snapshot.edition,bvid:record.bvid,scope:visit.scope) else { return }
                        copy(BookmarkAccess.prepare(visit,engine:engine,from:record).markdown(includeURL:links))
                    }
                    Button("同步到 Webhook",systemImage:"square.and.arrow.up") {
                        guard current,phase == .active,sheet == nil,clearTask == nil,linksRevision == P.Authorization.linkRevision,
                              self.snapshot?.edition === snapshot.edition,
                              VideoBookmarkStore.isCurrent(snapshot.edition,bvid:record.bvid,scope:visit.scope) else { return }
                        let prepared = BookmarkAccess.prepare(visit,engine:engine,from:record)
                        do {
                            sheet = .sync(try .init(scope:visit.scope,edition:snapshot.edition.id,
                                                   includeURL:links,record:prepared,linksRevision:linksRevision))
                        }
                        catch { status = error.localizedDescription }
                    }
                    Button("清空本视频书签",role:.destructive) {
                        guard current,phase == .active,self.snapshot?.revision == snapshot.revision else { return }
                        clearRequest = snapshot
                        confirmClear = true
                    }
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
                BookmarkEditor(initial:item,current:{ current && phase == .active },capture:{
                    guard current,phase == .active,sheet?.id == item.id.uuidString,item.route == engine.dlna.sessionID else { return nil }
                    return BookmarkAccess.point(visit,engine:engine,library:library)
                },submit:submit) { action in
                    guard let saved = item.item else { throw P.Issue.missing }
                    try perform(action,item:saved,edition:item.edition.id,route:item.route,editor:item.id)
                }
            case .index:
                BookmarkIndex(scope:visit.scope,bvid:visit.item.bv,rows:snapshot?.index ?? [],revision:snapshot?.revision,
                              links:links,current:{ current })
            case .sync(let selection):
                VideoBookmarkSync(scope:visit.scope,payload:selection.payload,current:{
                    guard current,sheet?.id == selection.id.uuidString,linksRevision == P.Authorization.linkRevision,
                          let snapshot,let record = snapshot.record,
                          VideoBookmarkStore.isCurrent(snapshot.edition,bvid:visit.item.bv,scope:visit.scope) else { return false }
                    return selection.matches(scope:visit.scope,edition:snapshot.edition.id,includeURL:links,
                        record:BookmarkAccess.prepare(visit,engine:engine,from:record),linksRevision:linksRevision)
                })
            }
        }
    }
    var body:some View {
        NavigationStack {
            List { if current { content } }
                .disabled(clearTask != nil)
                .overlay { if clearTask != nil { ProgressView("正在清空书签") } }
                .navigationTitle("书签笔记")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() }.disabled(clearTask != nil) } }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .sheet(item:$sheet,onDismiss:{
            guard closeAfterJump else { return }
            closeAfterJump = false
            dismiss()
        }) { panel($0) }
        .interactiveDismissDisabled(clearTask != nil)
        .onChange(of:linksRevision) {
            if case .sync(let selection) = sheet,selection.linksRevision != linksRevision {
                sheet = nil
                status = "链接偏好已变化，请重新预览同步内容。"
            }
        }
        .confirmationDialog("清空该视频所有分 P 的书签？",isPresented:$confirmClear,
                            titleVisibility:.visible,presenting:clearRequest) { request in
            Button("确认清空",role:.destructive) { clear(request) }
        }
        .onChange(of:current,initial:true) {
            if current { read() }
            else {
                loadTask?.cancel(); clearTask?.cancel()
                confirmClear = false; clearRequest = nil
                sheet = nil; snapshot = nil; dismiss()
            }
        }
        .onChange(of:phase) {
            if phase == .active { read() }
            else { loadTask?.cancel(); clearTask?.cancel(); confirmClear = false; clearRequest = nil }
        }
        .onDisappear { loadTask?.cancel(); clearTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for:VideoBookmarkStore.changed)) { change in
            guard (change.object as? NSNumber)?.intValue == visit.scope.primary,
                  change.userInfo?["revision"] as? UUID != snapshot?.revision else { return }
            confirmClear = false
            clearRequest = nil
            // Refresh the shared recent index for every commit. Preserve a
            // live form during that read when only a different BV changed.
            if let page = snapshot,!VideoBookmarkStore.isCurrent(page.edition,bvid:visit.item.bv,scope:visit.scope) {
                if case .sync = sheet { sheet = nil }
                snapshot = nil
                status = "本视频书签已在其他页面更新。"
            }
            read()
        }
    }
}

private struct BookmarkDraft:Identifiable {
    let id = UUID()
    let edition:VideoBookmarkPolicy.Edition
    let item:VideoBookmarkPolicy.Item?
    let route:UUID?
    var time,tag,note:String
}

private struct BookmarkEditor:View {
    typealias Policy = VideoBookmarkPolicy
    @State private var draft:BookmarkDraft
    @State private var failure:String?
    @State private var removing = false
    @State private var confirmJump = false
    @State private var copied = false
    @State private var job:Task<Void,Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    private let current:@MainActor () -> Bool
    private let capture:@MainActor () -> BpxPlaybackPoint?
    private let submit:@MainActor (BookmarkDraft,Bool) async throws -> Void
    private let perform:@MainActor (Policy.DetailAction) throws -> Void
    init(initial:BookmarkDraft,current:@escaping @MainActor () -> Bool,
         capture:@escaping @MainActor () -> BpxPlaybackPoint?,
         submit:@escaping @MainActor (BookmarkDraft,Bool) async throws -> Void,
         perform:@escaping @MainActor (Policy.DetailAction) throws -> Void) {
        _draft = State(initialValue:initial)
        self.current = current
        self.capture = capture
        self.submit = submit
        self.perform = perform
    }
    private func savedAction(_ action:Policy.DetailAction) {
        guard current(),phase == .active,job == nil,draft.item != nil else { return }
        copied = false
        do {
            try perform(action)
            if case .copy = action { copied = true }
        } catch { failure = error.localizedDescription }
    }
    private func savedDetails(_ item:Policy.Item) -> some View {
        let label = Policy.format(item.timeSec)
        let modified = item.hasChanges(time:draft.time,tag:draft.tag,note:draft.note)
        return Section {
            LabeledContent("时间点",value:label)
            LabeledContent("分类",value:item.tag.isEmpty ? "笔记" : item.tag)
            Button("跳到 \(label)",systemImage:"play.circle") {
                if modified { confirmJump = true }
                else { savedAction(.jump) }
            }
            .confirmationDialog("放弃未保存的修改并跳到 \(label)？",isPresented:$confirmJump,titleVisibility:.visible) {
                Button("放弃修改并跳转",role:.destructive) { savedAction(.jump) }
                Button("继续编辑",role:.cancel) {}
            }
            Button(copied ? "已复制此条" : "复制此条",systemImage:"doc.on.doc") { savedAction(.copy) }
        } header: { Text("已保存的书签") } footer: {
            if modified { Text("跳转和复制使用已保存的时间点和笔记。") }
        }
    }
    private func commit(_ remove:Bool) {
        guard job == nil,current(),phase == .active else { return }
        let frozen = draft
        failure = nil
        job = Task { @MainActor in
            defer { job = nil }
            do { try await submit(frozen,remove) }
            catch is CancellationError {
                if current() { failure = "已取消保存，请重新确认。" }
            } catch { if current() { failure = error.localizedDescription } }
        }
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    TextField("时间点",text:$draft.time)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("取当前播放进度",systemImage:"clock.arrow.circlepath") {
                        guard job == nil,current(),phase == .active else { return }
                        guard let point = capture() else {
                            failure = "当前进度不可用，已保留原时间点。"
                            return
                        }
                        draft.time = Policy.format(point.seconds)
                        failure = nil
                        copied = false
                    }.accessibilityIdentifier("bookmark-current-position")
                    Picker("分类",selection:$draft.tag) {
                        ForEach(Policy.tags,id:\.self) { Text($0).tag($0) }
                    }
                } footer: { Text("可输入 01:25、1:02:10、1 分 25 秒或纯秒数 85。留空记为 00:00。") }
                Section {
                    TextField("记下这一段的要点",text:Binding(get:{ draft.note },set:{
                        draft.note = Policy.limited($0)
                    }),axis:.vertical).lineLimit(4...12)
                } footer: { Text("\(draft.note.utf16.count) / \(Policy.maxNote)") }
                if let item = draft.item { savedDetails(item) }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                    Button("复制草稿") {
                        guard current(),phase == .active else { return }
                        UIPasteboard.general.setItems([["public.utf8-plain-text":draft.note]],options:[.localOnly:true])
                    }
                }
                if draft.item != nil {
                    Button("删除此条",role:.destructive) { removing = true }
                }
            }
            .disabled(job != nil)
            .overlay { if job != nil { ProgressView("正在保存书签") } }
            .navigationTitle(draft.item == nil ? "添加书签" : "编辑书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() }.disabled(job != nil) }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { commit(false) }.disabled(job != nil || draft.note.trimmed.isEmpty)
                }
            }
            .confirmationDialog("删除这条书签和笔记？",isPresented:$removing,titleVisibility:.visible) {
                Button("删除",role:.destructive) { commit(true) }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(job != nil)
        .onChange(of:phase) {
            if phase != .active { job?.cancel(); removing = false; confirmJump = false; copied = false }
        }
        .onDisappear { job?.cancel() }
    }
}

private struct BookmarkIndex:View {
    typealias P = VideoBookmarkPolicy
    let scope:HistoryScope
    let bvid:String
    let rows:[P.IndexEntry]
    let revision:UUID?
    let links:Bool
    let current:@MainActor () -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selected:P.Record?
    @State private var job:Task<Void,Never>?
    @State private var copied = false
    @State private var failure:String?
    private func open(_ item:P.IndexEntry) {
        guard current(),phase == .active,job == nil,rows.contains(item),let revision else { return }
        copied = false
        failure = nil
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let stored = try await VideoBookmarkStore.read(item.bvid,scope:scope,library:library,
                    current:{ current() && phase == .active })
                guard !Task.isCancelled,current(),phase == .active else { return }
                guard stored.revision == revision,stored.index.contains(item) else { throw P.Issue.stale }
                guard let record = stored.record else { throw P.Issue.missing }
                selected = record
            } catch is CancellationError { return }
            catch { if current(),!Task.isCancelled { failure = error.localizedDescription } }
        }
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
                            guard current(),phase == .active,selected == record,let revision,
                                  VideoBookmarkStore.isCurrent(revision,scope:scope) else { return }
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
                                            Text(verbatim:row.subtitle).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        VStack(alignment:.trailing) {
                                            if row.bvid == bvid {
                                                Text("当前视频").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                                            }
                                            Text("\(row.count) 条").font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .disabled(job != nil)
            .overlay { if job != nil { ProgressView("正在读取书签") } }
            .navigationTitle(selected == nil ? "全部视频书签" : "书签详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selected != nil {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("返回列表",systemImage:"chevron.left") { selected = nil }
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("返回当前视频") { dismiss() } }
            }
            .onChange(of:revision) { job?.cancel(); selected = nil; copied = false }
            .onChange(of:phase) { if phase != .active { job?.cancel() } }
            .onDisappear { job?.cancel() }
            .onReceive(NotificationCenter.default.publisher(for:VideoBookmarkStore.changed)) { event in
                if (event.object as? NSNumber)?.intValue == scope.primary {
                    job?.cancel(); selected = nil; copied = false
                }
            }
        }
    }
}
