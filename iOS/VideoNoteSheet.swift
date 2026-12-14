// GPL-3.0 · VideoNoteSection: the private video note editor.
import SwiftUI

struct VideoNoteSheet: View {
    let item: Media
    var time: Int = 0
    var aiSummary: String? = nil
    var aiOutline:[VideoNoteOutline] = []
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
                } else {
                    Section {
                        TextField("标题", text: titleBinding)
                        ForEach(editor.blocks.indices, id: \.self) { index in blockRow(index) }
                        Button("插入当前时间点") { insertStamp() }
                    } footer: {
                        Text("笔记按上游的 Quill delta 结构保存，时间点写进 tags。当前时间点取自播放器。")
                    }
                    if let issue {
                        Section { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if noteID != nil {
                        Section {
                            Button("删除这条笔记", role: .destructive) { Task { await remove() } }
                                .disabled(saving || removing)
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
            .navigationTitle("视频笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "保存中" : "保存") { Task { await save() } }
                        .disabled(!loggedIn || forbid || saving || !VideoNoteEditor.hasBody(editor))
                }
            }
            .task { await load() }
            .sheet(item:$noteDetail) { note in PublicNoteDetail(note:note) }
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
        let seconds = max(0, time)
        editor.blocks.append(.stamp(VideoNoteStamp(seconds: seconds, cid: item.cid, index: 1, cidCount: 1,
                                                   label: VideoNote.stamp(seconds))))
    }

    private func blank() -> VideoNoteDocument {
        VideoNoteDocument(title: item.title, blocks: [.text(VideoNoteText(text: ""))])
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard loggedIn else {
            editor = blank()
            return
        }
        do {
            let csrf = await Service.shared.csrf
            forbid = (try? await Service.shared.videoNoteForbid(aid: item.aid)) ?? false
            guard !forbid else { return }
            let archive = try await Service.shared.videoNoteArchive(aid: item.aid, csrf: csrf)
            let node = archive["data"]
            let list = node["note_ids"].exists ? node["note_ids"].list : node["noteIds"].list
            if let id = VideoNote.firstNoteID(list.map(\.text)) {
                noteID = id
                let info = try await Service.shared.videoNoteInfo(aid: item.aid, noteID: id)
                let data = info["data"]
                let document = VideoNoteCodec.decode(title: data["title"].text, content: data["content"].text)
                saved = document
                editor = document
            }
            applyDraft()
            Task { await loadPublic() }
        } catch {
            issue = error.localizedDescription
            editor = blank()
            applyDraft()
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
                                           cid: item.cid, pageIndex: 1, cidCount: 1, existing: saved)
            fromSummary = true
            issue = VideoNoteEditor.conflictMessage(hasExisting: saved != nil)
            return
        }
        if editor.blocks.isEmpty {
            editor = VideoNoteEditor.editableDocument(editor: editor, saved: saved, defaultTitle: item.title)
        }
        if editor.title.trimmed.isEmpty { editor.title = item.title }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let encoded = VideoNoteCodec.encode(editor)
            guard encoded.contentLength > 0 else { issue = "笔记正文为空"; return }
            let payload = VideoNotePayload(aid: item.aid, noteID: noteID,
                                           title: editor.title.trimmed.isEmpty ? item.title : editor.title,
                                           summary: encoded.summary, content: encoded.content,
                                           tags: encoded.tags, contentLength: encoded.contentLength)
            let id = try await Service.shared.saveVideoNote(payload, csrf: await Service.shared.csrf)
            if !id.isEmpty { noteID = id }
            saved = editor
            issue = VideoNoteEditor.saveFeedback(fromSummary: fromSummary)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func remove() async {
        guard let noteID else { return }
        removing = true
        defer { removing = false }
        do {
            try await Service.shared.deleteVideoNote(aid: item.aid, noteID: noteID, csrf: await Service.shared.csrf)
            self.noteID = nil
            saved = nil
            editor = blank()
            issue = "笔记已删除"
        } catch {
            issue = error.localizedDescription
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

