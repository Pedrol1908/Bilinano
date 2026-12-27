// GPL-3.0 · VideoNoteSection: the private video note editor.
import SwiftUI

struct VideoNoteSheet: View {
    let item: Media
    var time: Int = 0
    var aiSummary: String? = nil
    var aiOutline:[VideoNoteOutline] = []
    var summaryPart:VideoSummaryPolicy.Part? = nil
    var frameDraft:FrameNotePolicy.Draft? = nil
    var frameValid:() -> Bool = { true }
    var draftInput:VideoNoteDraftInput? = nil
    var onDraftApplied:(UUID) -> Void = { _ in }
    var timestampProvider:(() -> VideoNoteStamp?)? = nil
    @State private var playback:VideoNotePlayback.Session?
    @State private var jump:Jump?
    @State private var transfer:VideoNotePlayback.Transfer?
    @State private var failedPart:Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var preview = false
    @State private var sidePreview = false
    @State private var styles = VideoNoteStyles()
    private struct Jump:Identifiable {
        let id = UUID()
        let index:Int
        let stamp:VideoNoteStamp
        let destination:VideoNotePlayback.Destination?
    }
    @State private var edits = VideoNoteDraftState()
    @State private var summaryToken = UUID()
    @State private var latest:FrameNotePolicy.Baseline?
    @State private var refreshing = false
    @State private var requiresRefresh = false
    private var unverified:Bool { requiresRefresh || edits.submitted != nil }
    @Environment(\.scenePhase) private var phase
    @State private var lease:FrameNotePolicy.Key?
    @State private var owner = UUID()
    @State private var baseline:FrameNotePolicy.Baseline?
    @State private var initial:VideoNoteDocument?
    @State private var lastFrame:FrameNotePolicy.Draft?
    @State private var conflict = false
    @State private var discard = false
    @State private var confirmRemoval = false
    @State private var retry = 0
    private var registry:FrameNoteSession { FrameNoteSession.shared }
    private var dirty:Bool { initial != nil && editor != initial }
    private var current:Bool {
        guard let lease else { return false }
        return registry.edits.owns(lease,owner:owner) && frameValid() && lease.aid == item.aid &&
            lease.scope.accepts(library.historyScope,loggedIn:library.account?.id) && !library.privacy.locked
    }
    private func finishEdit(keep:Bool = true) {
        guard let lease else { return }
        var retained = registry.edits.draft(lease)
        if !keep { retained = nil }
        else if let baseline,initial != nil {
            retained = (dirty || unverified) ? FrameNotePolicy.Pending(baseline:baseline,editor:editor,
                last:lastFrame,fromSummary:fromSummary,state:edits) : nil
        }
        registry.edits.finish(lease,owner:owner,draft:retained)
        self.lease = nil
    }
    private func stopEditing() {
        finishEdit()
        close()
    }

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var loading = true
    @State private var forbid = false
    @State private var saved: VideoNoteDocument?
    @State private var noteID: String?
    @State private var editor = VideoNoteDocument(title: "", blocks: [])
    @State private var issue: String?
    @State private var saving = false
    @State private var removing = false
    @State private var fromSummary = false
    @State private var publicNotes:[PublicVideoNote] = []
    @State private var publicTotal = 0
    @State private var publicEnded = true
    @State private var loadingMore = false
    @State private var noteDetail: PublicVideoNote?
    private var loggedIn: Bool { library.account != nil }

    var body: some View {
        NavigationStack {
            GeometryReader { size in
                let wide = size.size.width >= 600 && !typeSize.isAccessibilitySize
                let reading = VideoNoteReading(editor)
                HStack(spacing:0) {
                    editorForm(reading,wide:wide)
                    if wide,current,!loading,!forbid,loggedIn,baseline != nil {
                        Divider()
                        sidePanel(reading).frame(width:260)
                    }
                }
            }
            .disabled(saving || removing || refreshing || transfer != nil)
            .safeAreaInset(edge:.bottom) { transferBar }
            .navigationTitle(frameDraft == nil ? "视频笔记" : "私有笔记草稿").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { stopEditing() }.disabled(saving || removing || transfer != nil)
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(saving ? "保存中" : (noteID == nil ? "保存到 B 站" : "更新到 B 站")) {
                        Task { await save() }
                    }
                        .disabled(!current || loading || forbid || saving || removing || refreshing || transfer != nil || conflict || unverified ||
                                  !dirty || !VideoNoteEditor.hasBody(editor))
                }
            }
            .task(id:retry) { await load() }
            .sheet(item:$noteDetail) { note in PublicNoteDetail(note:note) }
            .alert(item:$jump) { request in
                if case let .part(_,number,seconds)? = request.destination {
                    let text = dirty || unverified
                        ? "切换分 P 时会暂存本次登录会话的草稿。载入期间可以取消跳转。"
                        : "将切换至对应分 P。载入期间可以取消跳转。"
                    return Alert(title:Text("跳转到 P\(number) · \(VideoNote.stamp(seconds))？"),
                        message:Text(text),primaryButton:.default(Text("跳转")) { follow(request) },
                        secondaryButton:.cancel(Text("取消")))
                }
                return Alert(title:Text("暂时无法跳转"),
                    message:Text("请确认分 P 仍可播放、时间点在视频时长内，并且播放设备没有变化。"),
                    dismissButton:.default(Text("知道了")))
            }
        }
        .presentationSizing(.page)
        .interactiveDismissDisabled(saving || removing || transfer != nil)
        .onChange(of:transferState) { _,state in
            guard let transfer,let state else { return }
            switch state {
            case .preparing:break
            case .stay:
                self.transfer = nil
                failedPart = transfer.number
            case .close:
                self.transfer = nil
                stopEditing()
            }
        }
        .onDisappear { cancelTransfer(); finishEdit() }
        .onChange(of:edits.origins) { styles = VideoNoteStyles() }
        .onChange(of:library.historyScope) { old,_ in
            registry.edits.invalidate(old)
            close()
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { stopEditing() } }
        .onChange(of:item.key) { stopEditing() }
        .onChange(of:frameValid()) {
            if !frameValid() { stopEditing() }
        }
    }

    private var transferState:VideoNotePlayback.Transfer.State? {
        guard let transfer else { return nil }
        let engine = library.activeVideo
        return transfer.state(engine?.videoNoteSession(for:item),pending:engine?.pendingPartToken)
    }
    private func cancelTransfer() {
        guard let transfer else { return }
        self.transfer = nil
        if let engine = library.activeVideo,
           transfer.state(engine.videoNoteSession(for:item),pending:engine.pendingPartToken) == .preparing {
            engine.cancelPartSelection()
        }
    }
    @ViewBuilder private var transferBar:some View {
        if let transfer {
            HStack {
                ProgressView()
                Text("正在载入 P\(transfer.number)")
                Spacer()
                Button("取消跳转") { cancelTransfer() }
                    .accessibilityIdentifier("note-cancel-part")
            }.padding().background(.regularMaterial)
        } else if let failedPart {
            HStack {
                Text("未跳转到 P\(failedPart)，可以继续编辑或重新点选时间点。").font(.callout)
                Spacer()
                Button("关闭提示") { self.failedPart = nil }
            }.padding().background(.regularMaterial)
        }
    }

    private func editorForm(_ reading:VideoNoteReading,wide:Bool) -> some View {
            Form {
                if loading {
                    Section { ProgressView() }
                } else if forbid || !loggedIn {
                    Section {
                        Text(VideoNoteEditor.emptyMessage(isLoggedIn: loggedIn, forbid: forbid)).font(.footnote)
                    }
                } else if baseline == nil || !current {
                    Section {
                        Text(issue ?? "暂时无法读取私有笔记")
                        Button("重试") { retry += 1 }
                    }
                } else {
                    if conflict || unverified { verification }
                    if edits.undo != nil {
                        Button("撤销最近一次追加",systemImage:"arrow.uturn.backward") { undoAppend() }
                            .accessibilityIdentifier("note-undo-append")
                    }
                    if !wide {
                        Picker("笔记视图",selection:$preview) {
                            Text("编辑").tag(false)
                            Text("预览").tag(true)
                        }.pickerStyle(.segmented)
                        if !reading.links.isEmpty {
                            Section("跳到视频时间点") { links(reading) }
                        }
                    }
                    if !wide && (preview || saving) {
                        Section { previewBody(reading) } footer: {
                            Text("正文 \(reading.count) 字符")
                        }
                    } else {
                        Section {
                            TextField("标题", text: titleBinding)
                            ForEach(editor.blocks.indices, id: \.self) { index in
                                blockRow(index).swipeActions(allowsFullSwipe:false) {
                                    Button("移除",role:.destructive) {
                                        guard current,editor.blocks.indices.contains(index) else { return }
                                        editor.blocks.remove(at:index)
                                        edits.removeRow(index)
                                    }
                                }
                            }
                            Button("插入当前时间点",systemImage:"clock") { insertStamp() }
                            Button("添加正文",systemImage:"text.badge.plus") {
                                editor.blocks.append(.text(.init(text:"")))
                                edits.addRow()
                            }
                        } footer: {
                            Text(noteID == nil ? "保存后在 B 站新建私有笔记。" : "保存后更新 B 站现有的私有笔记。")
                            if !wide { Text("正文 \(reading.count) 字符") }
                            Text("关闭会在本次登录会话暂存草稿。退出账号或关闭应用后不再保留。")
                        }
                    }
                    if let issue {
                        Section { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if dirty || conflict || unverified {
                        Section {
                            Button("放弃当前草稿",role:.destructive) { discard = true }
                                .confirmationDialog("放弃未保存的修改？",isPresented:$discard,titleVisibility:.visible) {
                                    Button("放弃草稿并关闭",role:.destructive) { finishEdit(keep:false); close() }
                                    Button("取消",role:.cancel) {}
                                }
                        }
                    } else if noteID != nil && frameDraft == nil {
                        Section {
                            Button("删除这条笔记",role:.destructive) { confirmRemoval = true }
                                .confirmationDialog("确定删除云端私有笔记？",isPresented:$confirmRemoval,titleVisibility:.visible) {
                                    Button("删除",role:.destructive) { Task { await remove() } }
                                    Button("取消",role:.cancel) {}
                                }
                        }
                    }
                    if !publicNotes.isEmpty || !publicEnded {
                        Section {
                            ForEach(publicNotes) { note in
                                Button { noteDetail = note } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(note.title.isEmpty ? "未命名笔记" : note.title)
                                            .font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                                        HStack(spacing: 6) {
                                            Text(note.author?.name ?? "").lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text(String(note.likes) + " 赞")
                                        }.font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if !publicEnded {
                                Button(loadingMore ? "加载中" : "加载更多") { Task { await loadPublic() } }
                                    .disabled(loadingMore)
                            }
                        } header: {
                            Text("公开笔记 \(publicNotes.count)/\(publicTotal)")
                        } footer: {
                            Text("公开笔记由其他用户整理，点开可在本机阅读或跳转网页。")
                        }
                    }
                }
            }
    }

    private func links(_ reading:VideoNoteReading) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:112),spacing:8)],alignment:.leading,spacing:8) {
            ForEach(reading.links) { entry in
                Button {
                    selectStamp(entry.stamp,at:entry.id)
                } label: {
                    Label(stampTitle(entry.stamp),systemImage:"clock")
                        .font(.footnote.monospacedDigit()).frame(maxWidth:.infinity,minHeight:32)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("note-time-link-\(entry.id)")
            }
        }
    }

    private func sidePanel(_ reading:VideoNoteReading) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("笔记侧栏",selection:$sidePreview) {
                Text("时间点").tag(false)
                Text("实时预览").tag(true)
            }.pickerStyle(.segmented)
            ScrollView {
                if sidePreview { previewBody(reading) }
                else if reading.links.isEmpty {
                    Text("在正文下方插入当前时间点，即可从这里跳回视频。")
                        .font(.callout).foregroundStyle(.secondary)
                } else { links(reading) }
            }
            Divider()
            Text("正文 \(reading.count) 字符").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding()
    }

    private func previewBody(_ reading:VideoNoteReading) -> some View {
        LazyVStack(alignment:.leading,spacing:10) {
            if !editor.title.trimmed.isEmpty { Text(verbatim:editor.title).font(.headline) }
            if reading.rows.isEmpty { Text("尚无正文").foregroundStyle(.secondary) }
            ForEach(reading.rows) { row in
                switch row.block {
                case .text(let value):
                    Text(verbatim:row.text).bold(value.bold).italic(value.italic)
                        .underline(value.underline).strikethrough(value.strike)
                        .foregroundStyle(value.highlight ? Color.black : Color.primary)
                        .background(value.highlight ? Color(red:1,green:243.0/255,blue:89.0/255) : Color.clear)
                        .textSelection(.enabled)
                case .quote:
                    Text(verbatim:row.text).foregroundStyle(.secondary).padding(.leading,10)
                        .overlay(alignment:.leading) { Capsule().fill(.secondary.opacity(0.45)).frame(width:3) }
                        .textSelection(.enabled)
                case .stamp(let stamp):
                    Button { selectStamp(stamp,at:row.id) } label: {
                        Label(stampTitle(stamp),systemImage:"play.circle").font(.callout.monospacedDigit())
                    }.buttonStyle(.borderless)
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .accessibilityIdentifier("note-live-preview")
    }

    private var titleBinding: Binding<String> {
        Binding(get: { editor.title }, set: { editor.title = $0 })
    }

    @ViewBuilder private func blockRow(_ index: Int) -> some View {
        if editor.blocks.indices.contains(index) {
            switch editor.blocks[index] {
            case .stamp(let row):
                Button {
                    selectStamp(row,at:index)
                } label: {
                    HStack {
                        Label(stampTitle(row),systemImage:"clock")
                        Spacer()
                        Image(systemName:"play.circle").accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("note-jump-\(index)")
                .accessibilityHint("跳到对应时间点。切换分 P 前会请求确认。")
            case .text(let row):
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    if row.list { Text("•").accessibilityHidden(true) }
                    TextField("正文",text:textBinding(index),axis:.vertical)
                        .lineLimit(1...6).bold(row.bold).italic(row.italic)
                        .underline(row.underline).strikethrough(row.strike)
                        .background(row.highlight ? Color.yellow.opacity(0.25) : Color.clear)
                    styleMenu(row,at:index)
                }
            case .quote(_):
                TextField("引用", text: textBinding(index), axis: .vertical).lineLimit(1...6)
            }
        }
    }

    private func styleMenu(_ row:VideoNoteText,at index:Int) -> some View {
        let document = editor
        func perform(_ action:VideoNoteStyles.Action) {
            guard current,phase == .active,!saving,!removing,!refreshing,document == editor else { return }
            styles.apply(action,at:index,shown:row,to:&editor)
        }
        return Menu {
            ForEach(VideoNoteStyles.Format.allCases,id:\.self) { format in
                Button { perform(.toggle(format)) } label: {
                    Label(format.rawValue,systemImage:row[keyPath:format.field] ? "checkmark" : format.icon)
                }
            }
            Divider()
            Button("撤销格式",systemImage:"arrow.uturn.backward") { perform(.undo) }
                .disabled(!styles.canUndo(index))
            Button("重做格式",systemImage:"arrow.uturn.forward") { perform(.redo) }
                .disabled(!styles.canRedo(index))
        } label: {
            Image(systemName:"textformat").frame(minWidth:40,minHeight:40).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("第 \(index+1) 段正文格式")
        .accessibilityIdentifier("note-style-\(index)")
    }

    private func stampTitle(_ stamp:VideoNoteStamp) -> String {
        var prefix = ""
        if let engine = library.activeVideo,engine.videoNoteSession(for:item) == playback,playback != nil,
           engine.parts.count > 1,let position = engine.parts.firstIndex(where:{ $0.id == stamp.cid }) {
            let part = engine.parts[position]
            prefix = "P\(part.number > 0 ? part.number : position + 1) · "
        } else if stamp.cidCount > 1,stamp.index >= 0,stamp.index < stamp.cidCount {
            prefix = "P\(stamp.index + 1) · "
        }
        return prefix + "[" + stamp.label + "]"
    }

    private func selectStamp(_ stamp:VideoNoteStamp,at index:Int) {
        guard current,phase == .active,!saving,!removing,!refreshing,
              editor.blocks.indices.contains(index),editor.blocks[index] == .stamp(stamp) else { return }
        var destination:VideoNotePlayback.Destination?
        if let playback,let engine = library.activeVideo,engine.videoNoteSession(for:item) == playback {
            destination = VideoNotePlayback.destination(stamp,current:playback.cid,
                duration:engine.surfaceDuration,parts:engine.parts)
        }
        let request = Jump(index:index,stamp:stamp,destination:destination)
        if case .current? = destination { follow(request) }
        else { jump = request }
    }

    private func follow(_ request:Jump) {
        guard current,phase == .active,!saving,!removing,!refreshing,transfer == nil,
              editor.blocks.indices.contains(request.index),editor.blocks[request.index] == .stamp(request.stamp) else { return }
        guard let playback,let destination = request.destination,let engine = library.activeVideo,
              engine.followVideoNote(request.stamp,item:item,session:playback,destination:destination) else {
            jump = Jump(index:request.index,stamp:request.stamp,destination:nil)
            return
        }
        failedPart = nil
        if case .part(let cid,let number,_) = destination,engine.pendingPartCID == cid,
           let token = engine.pendingPartToken,engine.videoNoteSession(for:item) == playback {
            // Preserve the focused draft and scroll position until the old
            // part releases ownership. No automatic save or retry.
            transfer = .init(origin:playback,token:token,number:number)
            return
        }
        // A same-part seek or synchronous handoff has no pending request.
        stopEditing()
    }

    private func textBinding(_ index: Int) -> Binding<String> {
        Binding(get: {
            guard editor.blocks.indices.contains(index) else { return "" }
            switch editor.blocks[index] {
            case .text(let row): return row.text
            case .quote(let row): return row.text
            case .stamp(let row): return row.label
            }
        }, set: { value in
            guard editor.blocks.indices.contains(index) else { return }
            switch editor.blocks[index] {
            case .text(var row): row.text = value; editor.blocks[index] = .text(row)
            case .quote(var row): row.text = value; editor.blocks[index] = .quote(row)
            case .stamp(var row): row.label = value; editor.blocks[index] = .stamp(row)
            }
        })
    }

    private func insertStamp() {
        guard current,item.cid > 0 else { return }
        let stamp:VideoNoteStamp
        if let timestampProvider {
            guard let playback,let engine = library.activeVideo,engine.videoNoteSession(for:item) == playback,
                  let position = timestampProvider(),position.cid == item.cid,
                  let captured = VideoNotePlayback.stamp(cid:position.cid,pages:engine.parts.map(\.id),
                                                         seconds:position.seconds) else {
                issue = "当前播放位置不可用，请稍后再试。"
                return
            }
            stamp = captured
        } else if let frameDraft { stamp = frameDraft.stamp }
        else {
            let seconds = max(0,time)
            stamp = VideoNoteStamp(seconds:seconds,cid:item.cid,index:summaryPart?.index ?? 0,
                cidCount:summaryPart?.count ?? 1,label:VideoNote.stamp(seconds))
        }
        editor.blocks.append(.stamp(stamp))
        edits.addRow()
    }

    private func blank() -> VideoNoteDocument {
        VideoNoteDocument(title: item.title, blocks: [.text(VideoNoteText(text: ""))])
    }

    private func load() async {
        guard baseline == nil else { return }
        loading = true
        defer { loading = false }
        issue = nil
        guard loggedIn,let key = FrameNotePolicy.Key(scope:library.historyScope,aid:item.aid),
              key.scope.accepts(library.historyScope,loggedIn:library.account?.id),frameValid(),
              !library.privacy.locked else { return }
        if let frameDraft,frameDraft.key != key || frameDraft.stamp.cid != item.cid {
            issue = "截图与当前账号或分 P 不符"
            return
        }
        if let draftInput,draftInput.key != key || draftInput.cid != item.cid {
            issue = "草稿与当前账号或分 P 不符。"
            return
        }
        guard registry.edits.acquire(key,owner:owner) else {
            issue = "这个视频已有笔记正在编辑，请先关闭原编辑器。"
            return
        }
        lease = key
        playback = library.activeVideo?.videoNoteSession(for:item)
        let unsaved = registry.edits.draft(key)
        do {
            let remote = try await Service.shared.privateNoteSnapshot(key)
            guard current,!Task.isCancelled,lease == key else { return }
            openDraft(unsaved,remote:remote)
            Task { await loadPublic() }
        } catch {
            guard current,!Task.isCancelled,lease == key else { return }
            if (error as? VideoNoteError) == .forbidden { forbid = true }
            if !forbid,let unsaved {
                openDraft(unsaved,remote:nil)
                issue = "未能读取云端笔记。已恢复本机草稿，刷新核对后才能提交。"
            } else {
                issue = error.localizedDescription
                finishEdit()
            }
        }
    }

    private func openDraft(_ pending:FrameNotePolicy.Pending?,remote:FrameNotePolicy.Baseline?) {
        guard let start = pending?.baseline ?? remote else { return }
        adopt(start)
        if let pending {
            editor = pending.editor
            edits = pending.state ?? VideoNoteDraftState(editor,savedCount:start.saved?.blocks.count ?? 0)
            lastFrame = pending.last
            fromSummary = pending.fromSummary
            issue = "已恢复本机草稿。"
            if let remote { reconcile(remote) }
            else { requiresRefresh = true }
        }
        if let draftInput {
            if append(draftInput.blocks,id:draftInput.id,ai:true) || edits.tokens.contains(draftInput.id) {
                onDraftApplied(draftInput.id)
            }
        } else if let frameDraft {
            if frameDraft != lastFrame,append(frameDraft.blocks,id:frameDraft.id,ai:false) {
                lastFrame = frameDraft
            }
        } else if let aiSummary {
            let blocks = VideoNoteEditor.draft(title:item.title,summary:aiSummary,outline:aiOutline,
                cid:item.cid,pageIndex:summaryPart?.index ?? 0,cidCount:summaryPart?.count ?? 1,existing:nil).blocks
            _ = append(blocks,id:summaryToken,ai:true,banner:"\n\n来自 AI 总结的草稿，尚未保存\n")
        }
    }
    private func adopt(_ remote:FrameNotePolicy.Baseline) {
        styles = VideoNoteStyles()
        baseline = remote
        saved = remote.saved
        noteID = remote.id
        editor = remote.saved ?? blank()
        initial = editor
        edits = VideoNoteDraftState(editor,savedCount:remote.saved?.blocks.count ?? 0)
        lastFrame = nil
        fromSummary = false
        latest = nil
        conflict = false
        requiresRefresh = false
    }
    private func append(_ blocks:[VideoNoteBlock],id:UUID,ai:Bool,banner:String? = nil) -> Bool {
        guard current,!saving,!removing,!forbid,let merged = edits.append(blocks,token:id,to:editor,
            title:item.title,banner:banner,fromSummary:fromSummary) else { return false }
        editor = merged
        fromSummary = fromSummary || ai
        issue = "已追加到本机草稿，确认保存后才会提交到 B 站。"
        return true
    }
    private func undoAppend() {
        guard current,!saving,!removing else { return }
        guard let restored = edits.restore(editor) else {
            issue = "追加的内容已被修改，无法自动撤销。"
            return
        }
        editor = restored.document
        fromSummary = restored.fromSummary
        issue = "已撤销最近一次追加，其他编辑已保留。"
    }

    // getPublicVideoNoteList: nextPage = loaded / 10 + 1, ended at the total or an empty page.
    private func loadPublic() async {
        guard current,!loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = VideoNotePublic.nextPage(loaded: publicNotes.count)
            let data = try await Service.shared.publicVideoNotes(aid: item.aid, page: page)
            guard current,!Task.isCancelled else { return }
            let parsed = VideoNotePublic.list(data)
            let known = Set(publicNotes.map(\.cvid))
            publicNotes += parsed.notes.filter { !known.contains($0.cvid) }
            publicTotal = max(parsed.page.total, publicNotes.count)
            publicEnded = VideoNotePublic.ended(loaded: publicNotes.count, total: publicTotal, received: parsed.notes.count)
        } catch {
            publicEnded = true
            if issue == nil { issue = error.localizedDescription }
        }
    }

    private var verification:some View {
        Section {
            Text(conflict ? "云端笔记有新修改。请先对比两个版本，当前草稿仍保留在本机。" :
                "暂时无法确认云端版本。刷新核对之前不会再次提交。").font(.footnote)
            Button(refreshing ? "正在核对" : "刷新核对") { Task { await refreshNote() } }
                .accessibilityIdentifier("note-refresh-snapshot")
            if let latest,conflict {
                DisclosureGroup("查看云端版本") {
                    if let document = latest.saved {
                        Text(document.title).font(.headline)
                        Text(VideoNoteCodec.plainText(document)).textSelection(.enabled)
                    } else { Text("云端目前没有私有笔记。") }
                }
                if !unverified,let initial,let added = edits.additions(editor:editor,initial:initial),
                   latest.saved?.blocks.suffix(added.count).elementsEqual(added) != true {
                    Button("把新增段落追加到云端新版的本机草稿") {
                        guard current,self.latest == latest else { return }
                        let ai = fromSummary
                        adopt(latest)
                        _ = append(added,id:UUID(),ai:ai)
                    }
                }
            }
        }
    }
    private func reconcile(_ remote:FrameNotePolicy.Baseline) {
        requiresRefresh = false
        if let submitted = edits.submitted,let saved = remote.saved,
           (baseline?.id == nil || baseline?.id == remote.id),
           submitted == saved,let clean = try? edits.normalized(editor) {
            let local = clean.document
            if local == submitted {
                adopt(remote)
                issue = "已核对，云端已保存这份笔记。"
            } else if local.blocks.starts(with:submitted.blocks) {
                // A successful timed-out save can be followed by new edits.
                // Rebase only the still local tail, never append it twice.
                let ai = fromSummary
                adopt(remote)
                editor = local
                edits = VideoNoteDraftState(local,savedCount:saved.blocks.count)
                fromSummary = ai
                issue = "已确认上次保存成功。之后的本机修改仍未提交。"
            } else {
                // The submitted rows themselves were edited. Keep the local
                // version for comparison and prohibit an automatic merge.
                latest = remote
                conflict = true
                issue = "上次保存已成功，当前草稿含后续改动。请先对比云端版本。"
            }
            return
        }
        edits.submitted = nil
        conflict = remote != baseline
        latest = conflict ? remote : nil
        issue = conflict ? "云端已变化，已停止覆盖。" : "已核对云端版本，保留本机修改。"
    }
    private func refreshNote() async {
        guard let key = lease,current,!loading,!refreshing,!saving,!removing,phase == .active else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let remote = try await Service.shared.privateNoteSnapshot(key)
            guard current,!Task.isCancelled,lease == key,phase == .active else { return }
            reconcile(remote)
        } catch {
            guard current,lease == key else { return }
            requiresRefresh = true
            issue = "核对失败，本机草稿已保留。请稍后再次刷新。"
        }
    }

    private func unchanged(_ key:FrameNotePolicy.Key) async throws -> Bool {
        let latest = try await Service.shared.privateNoteSnapshot(key)
        guard current,phase == .active,!Task.isCancelled,lease == key else { return false }
        guard latest == baseline else {
            self.latest = latest
            conflict = true
            issue = "云端笔记已变化，已停止操作。草稿仍在本机，请复制需要的内容后再处理。"
            return false
        }
        return true
    }
    private func save() async {
        guard current,let key = lease,let baseline,!loading,!forbid,!saving,!removing,!conflict,
              phase == .active,!refreshing,!unverified,dirty,VideoNoteEditor.hasBody(editor) else { return }
        saving = true
        defer { saving = false }
        do {
            let clean = try edits.normalized(editor)
            var document = clean.document
            if document.title.trimmed.isEmpty { document.title = item.title }
            let encoded = try baseline.encode(document,origins:clean.origins)
            let payload = VideoNotePayload(aid:key.aid,noteID:baseline.id,title:document.title,
                summary:encoded.summary,content:encoded.content,tags:encoded.tags,
                contentLength:encoded.contentLength,publish:false)
            guard try await unchanged(key) else { return }
            edits.submitted = document
            let id = try await Service.shared.commitPrivateNote(payload,key:key)
            guard current,lease == key else { return }
            let summary = fromSummary
            adopt(.init(id:id,saved:document,raw:encoded.content))
            issue = VideoNoteEditor.saveFeedback(fromSummary:summary)
        } catch {
            guard current,lease == key else { return }
            if edits.submitted != nil {
                issue = VideoNoteDraftState.timedOut(error) ?
                    "保存请求超时，草稿已保留。请刷新核对后再决定是否重试。" :
                    "暂时无法确认是否已保存，草稿已保留。请先刷新核对。"
            } else { issue = error.localizedDescription }
        }
    }

    private func remove() async {
        guard current,let key = lease,let noteID,!loading,!forbid,!saving,!removing,!conflict,
              phase == .active,!dirty,!unverified,!refreshing,frameDraft == nil else { return }
        removing = true
        defer { removing = false }
        do {
            guard try await unchanged(key) else { return }
            try await Service.shared.removePrivateNote(noteID,key:key)
            guard current,lease == key else { return }
            adopt(.empty)
            issue = "笔记已删除"
        } catch {
            if current { issue = error.localizedDescription }
        }
    }
}
struct PublicNoteDetail: View {
    let note: PublicVideoNote
    @Environment(\.dismiss) private var close
    @State private var document: VideoNoteDocument?
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(note.title.isEmpty ? "公开笔记" : note.title).font(.headline)
                    if !note.summary.isEmpty { Text(note.summary).font(.footnote).foregroundStyle(.secondary) }
                    if let author = note.author, !author.name.isEmpty { Text(author.name).font(.caption) }
                    if let url = VideoNotePublic.safeWebURL(note.webURL) { Link("在网页查看", destination: url) }
                }
                if let document {
                    ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in row(block) }
                } else if let issue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("公开笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { close() } }
            .task { await load() }
        }
    }
    @ViewBuilder private func row(_ block: VideoNoteBlock) -> some View {
        switch block {
        case .text(let row):
            Text(row.text).font(row.bold ? .body.bold() : .body)
                .underline(row.underline).strikethrough(row.strike).italic(row.italic)
                .listRowBackground(row.highlight ? Color.yellow.opacity(0.25) : Color.clear)
        case .quote(let row):
            Text(row.text).italic().foregroundStyle(.secondary)
        case .stamp(let row):
            Label("[" + row.label + "]", systemImage: "clock").font(.caption)
        }
    }
    private func load() async {
        do {
            let data = try await Service.shared.publicVideoNote(cvid: note.cvid)
            document = VideoNoteCodec.decode(title: data["title"].text, content: data["content"].text)
        } catch { issue = error.localizedDescription }
    }
}
