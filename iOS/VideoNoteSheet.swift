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
            retained = dirty ? FrameNotePolicy.Pending(baseline:baseline,editor:editor,
                last:lastFrame,fromSummary:fromSummary) : nil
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
            Form {
                if loading {
                    Section { ProgressView() }
                } else if forbid || !loggedIn {
                    Section {
                        Text(VideoNoteEditor.emptyMessage(isLoggedIn: loggedIn, forbid: forbid)).font(.footnote)
                    }
                } else if baseline == nil {
                    Section {
                        Text(issue ?? "暂时无法读取私有笔记")
                        Button("重试") { retry += 1 }
                    }
                } else {
                    Section {
                        TextField("标题", text: titleBinding)
                        ForEach(editor.blocks.indices, id: \.self) { index in blockRow(index) }
                        Button("插入当前时间点") { insertStamp() }
                    } footer: {
                        Text("只保存为私有笔记。关闭时未保存的草稿会暂存在当前账号的本次会话中。")
                    }
                    if let issue {
                        Section { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if dirty || conflict {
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
            .disabled(saving || removing)
            .navigationTitle(frameDraft == nil ? "视频笔记" : "私有笔记草稿").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { stopEditing() }.disabled(saving || removing)
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(saving ? "保存中" : "保存") { Task { await save() } }
                        .disabled(!current || loading || forbid || saving || removing || conflict ||
                                  !dirty || !VideoNoteEditor.hasBody(editor))
                }
            }
            .task(id:retry) { await load() }
            .sheet(item:$noteDetail) { note in PublicNoteDetail(note:note) }
        }
        .interactiveDismissDisabled(saving || removing)
        .onDisappear { finishEdit() }
        .onChange(of:library.historyScope) { old,_ in
            registry.edits.invalidate(old)
            close()
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { stopEditing() } }
        .onChange(of:frameValid()) {
            if !frameValid() { stopEditing() }
        }
    }

    private var titleBinding: Binding<String> {
        Binding(get: { editor.title }, set: { editor.title = $0 })
    }

    @ViewBuilder private func blockRow(_ index: Int) -> some View {
        if editor.blocks.indices.contains(index) {
            switch editor.blocks[index] {
            case .stamp(let row):
                Label("[" + row.label + "]", systemImage: "clock")
            case .text(_):
                TextField("正文", text: textBinding(index), axis: .vertical).lineLimit(1...6)
            case .quote(_):
                TextField("引用", text: textBinding(index), axis: .vertical).lineLimit(1...6)
            }
        }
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
        if let frameDraft { editor.blocks.append(.stamp(frameDraft.stamp)); return }
        let seconds = max(0, time)
        editor.blocks.append(.stamp(VideoNoteStamp(seconds:seconds,cid:item.cid,index:summaryPart?.index ?? 1,
                                                  cidCount:summaryPart?.count ?? 1,
                                                   label: VideoNote.stamp(seconds))))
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
        guard registry.edits.acquire(key,owner:owner) else {
            issue = "这个视频已有笔记正在编辑，请先关闭原编辑器。"
            return
        }
        lease = key
        do {
            let remote = try await Service.shared.privateNoteSnapshot(key)
            guard current,!Task.isCancelled,lease == key else { return }
            let unsaved = registry.edits.draft(key)
            baseline = unsaved?.baseline ?? remote
            saved = baseline?.saved
            noteID = baseline?.id
            let original = saved ?? blank()
            initial = original
            editor = unsaved?.editor ?? original
            fromSummary = unsaved?.fromSummary ?? false
            lastFrame = unsaved?.last
            if let unsaved,unsaved.baseline != remote {
                conflict = true
                issue = "云端笔记已变化。这里保留了旧草稿，可复制内容或放弃草稿后重新打开。"
            } else if let frameDraft {
                if frameDraft != lastFrame {
                    editor = frameDraft.appending(to:editor,saved:saved,title:item.title)
                    lastFrame = frameDraft
                }
                fromSummary = false
                issue = "时间点和摘录已加入私有笔记草稿。确认保存后才会写入云端。"
            } else if unsaved != nil {
                issue = aiSummary == nil ? "已恢复未保存的草稿" : "已有未保存的草稿，本次未添加 AI 总结。"
            } else { applyDraft() }
            Task { await loadPublic() }
        } catch {
            guard !Task.isCancelled,lease == key else { return }
            if (error as? VideoNoteError) == .forbidden { forbid = true }
            issue = error.localizedDescription
            finishEdit()
        }
    }

    // getPublicVideoNoteList: nextPage = loaded / 10 + 1, ended at the total or an empty page.
    private func loadPublic() async {
        guard !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = VideoNotePublic.nextPage(loaded: publicNotes.count)
            let data = try await Service.shared.publicVideoNotes(aid: item.aid, page: page)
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

    // AiSummaryNoteDraftPolicy: an AI draft is appended to the saved note.
    private func applyDraft() {
        if let aiSummary {
            editor = VideoNoteEditor.draft(title: item.title, summary: aiSummary, outline: aiOutline,
                                           cid:item.cid,pageIndex:summaryPart?.index ?? 0,
                                           cidCount:summaryPart?.count ?? 1,existing:saved)
            fromSummary = true
            issue = VideoNoteEditor.conflictMessage(hasExisting: saved != nil)
            return
        }
        if editor.blocks.isEmpty {
            editor = VideoNoteEditor.editableDocument(editor: editor, saved: saved, defaultTitle: item.title)
        }
        if editor.title.trimmed.isEmpty { editor.title = item.title }
    }

    private func unchanged(_ key:FrameNotePolicy.Key) async throws -> Bool {
        let latest = try await Service.shared.privateNoteSnapshot(key)
        guard current,phase == .active,!Task.isCancelled,lease == key else { return false }
        guard latest == baseline else {
            conflict = true
            issue = "云端笔记已变化，已停止操作。草稿仍在本机，请复制需要的内容后再处理。"
            return false
        }
        return true
    }
    private func save() async {
        guard current,let key = lease,let baseline,!loading,!forbid,!saving,!removing,!conflict,
              phase == .active,VideoNoteEditor.hasBody(editor) else { return }
        saving = true
        defer { saving = false }
        do {
            var document = editor
            if document.title.trimmed.isEmpty { document.title = item.title }
            let encoded = try baseline.encode(document)
            let payload = VideoNotePayload(aid:key.aid,noteID:baseline.id,title:document.title,
                summary:encoded.summary,content:encoded.content,tags:encoded.tags,
                contentLength:encoded.contentLength,publish:false)
            guard try await unchanged(key) else { return }
            let id = try await Service.shared.commitPrivateNote(payload,key:key)
            guard current,lease == key else { return }
            noteID = id
            saved = document
            editor = document
            initial = document
            self.baseline = .init(id:id,saved:document,raw:encoded.content)
            issue = VideoNoteEditor.saveFeedback(fromSummary:fromSummary)
        } catch {
            if current { issue = error.localizedDescription }
        }
    }

    private func remove() async {
        guard current,let key = lease,let noteID,!loading,!forbid,!saving,!removing,!conflict,
              phase == .active,!dirty,frameDraft == nil else { return }
        removing = true
        defer { removing = false }
        do {
            guard try await unchanged(key) else { return }
            try await Service.shared.removePrivateNote(noteID,key:key)
            guard current,lease == key else { return }
            self.noteID = nil
            saved = nil
            editor = blank()
            initial = editor
            baseline = .empty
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
