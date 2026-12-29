// GPL-3.0 · BpxBuiltinCatalog, CommentInputDialog and BpxComposerPanelContent.
import SwiftUI

struct BpxCommentFormatterSetting:View {
    @AppStorage(BpxCommentFormatterPolicy.key) private var enabled = false
    var body:some View {
        Toggle("评论排版与防剧透助手",isOn:$enabled)
            .accessibilityIdentifier("bpx-comment-formatter-toggle")
        Text("在视频评论和回复框点按排版按钮，预览时间轴换行、剧透预警或标点清理。确认后只改本机草稿，不会发布。手动编辑会清除排版撤销记录。")
            .font(.caption).foregroundStyle(.secondary)
        NavigationLink("评论贴纸包") { BpxStickerPanel() }
    }
}

struct BpxCommentFormatter:View {
    private typealias Policy = BpxCommentFormatterPolicy
    let editor:VideoReplyDraft
    private var text:String { editor.text }
    @Binding var selection:TextSelection?
    let focus:FocusState<Bool>.Binding
    let scope:HistoryScope
    let parent:String
    let reply:Bool
    let replyToName:String
    let current:()->Bool
    var pictures:PictureDraft? = nil

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxCommentFormatterPolicy.key) private var enabled = false
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @State private var history = Policy.History()
    @State private var historyOwner:ReplyThreadPolicy.DraftVersion?
    @State private var panel:Visit?
    @State private var restore:Policy.Draft?
    @State private var issue:String?
    private struct Visit:Identifiable {
        let id = UUID()
        let scope:HistoryScope
        let parent:String
        let reply:Bool
        let draft:Policy.Draft
        let editorVersion:ReplyThreadPolicy.DraftVersion
        let undo:Policy.Draft?
        let source:BpxComposerPage?
        let tools:BpxComposerCatalog?
        let stickers:Bool
        let attachmentOwner:ObjectIdentifier?
    }

    private var page:BpxComposerPage? {
        BpxComposerPage(library:library,scope:scope,parent:parent,replyTo:replyToName)
    }
    private var installed:Bool {
        !privateMode && page != nil && revision == BpxLocalTrackStore.revision &&
            BpxLocalTrackStore.enabled.contains { $0.composer != nil }
    }
    private var stickers:Bool { pictures != nil && page != nil && !privateMode }
    private var allowed:Bool {
        (enabled || installed || stickers) && editor.pending == nil &&
            !privateMode && !library.privacy.locked && !library.showLogin &&
            scope.primary > 0 && scope.accepts(library.historyScope,loggedIn:library.account?.id) && current()
    }
    private func open(extensionPanel:Bool,stickerPanel:Bool = false) {
        guard (stickerPanel ? stickers : (extensionPanel ? installed : enabled)) else { return }
        let tools = extensionPanel ? BpxComposerCatalog() : nil
        guard !extensionPanel || tools != nil else { return }
        guard allowed,phase == .active,panel == nil else { return }
        guard text.utf16.count <= Policy.maxLength else {
            issue = "草稿超过 1000 字，请缩短后再排版。"
            return
        }
        var selected:NSRange?
        if let selection {
            guard case .selection(let range) = selection.indices,
                  (range.lowerBound == text.endIndex || text.indices.contains(range.lowerBound)),
                  (range.upperBound == text.endIndex || text.indices.contains(range.upperBound)) else {
                issue = "请在输入框重新选择文字或点按一个位置。"
                return
            }
            selected = NSRange(range,in:text)
        }
        guard let draft = Policy.Draft(text,selection:selected) else {
            issue = "选区已变化，请重新选择。"
            return
        }
        if !sameEditor(historyOwner) { history = Policy.History() }
        history.invalidateIfChanged(text,mentions:editor.mentions)
        restore = focus.wrappedValue ? draft : nil
        panel = Visit(scope:scope,parent:parent,reply:reply,draft:draft,editorVersion:editor.version,
                      undo:history.undoTarget(text,mentions:editor.mentions),
                      source:page,tools:tools,stickers:stickerPanel,attachmentOwner:pictures.map { ObjectIdentifier($0) })
        focus.wrappedValue = false
    }
    private func invalidate() {
        history = Policy.History()
        historyOwner = nil
        restore = nil
        issue = nil
        panel = nil
    }
    private func sameEditor(_ expected:ReplyThreadPolicy.DraftVersion?) -> Bool {
        // Photos are managed separately. A text undo must never revert an
        // attachment, and an attached sticker does not delete undo history.
        guard let expected else { return false }
        return expected.session == editor.session && expected.revision == editor.version.revision
    }
    private func apply(_ visit:Visit,_ action:Policy.Action,_ approved:Policy.Draft) {
        guard enabled,visit.tools == nil,!visit.stickers,
              Policy.preview(action,draft:visit.draft,undo:visit.undo).replacement == approved else { return }
        applyExtension(visit,approved,undo:action == .undo)
    }
    private func owns(_ visit:Visit) -> Bool {
        guard panel?.id == visit.id,allowed,sameEditor(visit.editorVersion),
              visit.scope == scope,visit.parent == parent,visit.reply == reply,
              visit.source == page,visit.draft.matches(text) else { return false }
        if visit.stickers {
            guard visit.source != nil,stickers,let pictures,visit.attachmentOwner == ObjectIdentifier(pictures) else { return false }
        } else if let tools = visit.tools {
            guard visit.source != nil,phase == .active,tools.revision == BpxLocalTrackStore.revision else { return false }
        } else {
            guard phase == .active,enabled else { return false }
        }
        // The text field can clear its selection on resigning focus. If a
        // selection remains, it must still point at the reviewed range.
        if let selection {
            guard case .selection(let range) = selection.indices,
                  (range.lowerBound == text.endIndex || text.indices.contains(range.lowerBound)),
                  (range.upperBound == text.endIndex || text.indices.contains(range.upperBound)),
                  NSRange(range,in:text) == visit.draft.selection else { return false }
        }
        return true
    }
    private func applyExtension(_ visit:Visit,_ approved:Policy.Draft,undo:Bool) {
        var next = history
        guard phase == .active,owns(visit),
              let mentions = next.edit(original:visit.draft,approved:approved,current:text,
                                       mentions:editor.mentions,undo:undo),
              editor.applyComposer(approved,mentions:mentions,expected:visit.editorVersion) else {
            if panel?.id == visit.id { invalidate() }
            return
        }
        history = next
        historyOwner = editor.version
        restore = approved
        panel = nil
        selection = nil
    }
    private func attach(_ visit:Visit,_ image:DraftPhoto,expected:[UUID]) -> Bool {
        guard phase == .active,owns(visit),let pictures,visit.attachmentOwner == ObjectIdentifier(pictures),
              let me = library.account,me.id == scope.primary,
              pictures.appendCommentSticker(image,user:me.id,expected:expected) else { return false }
        // Preserve both the draft and the original selection. Publishing
        // remains the existing explicit action of this comment editor.
        panel = nil
        return true
    }
    private func refocus() {
        defer { restore = nil }
        guard allowed,phase == .active,let draft = restore,draft.matches(text),
              let range = Range(draft.selection,in:text) else { return }
        focus.wrappedValue = true
        selection = range.isEmpty ? TextSelection(insertionPoint:range.lowerBound) : TextSelection(range:range)
    }

    var body:some View {
        Group {
            if (enabled && installed) || (stickers && (enabled || installed)) {
                Menu {
                    if enabled { Button("内置智能排版") { open(extensionPanel:false) } }
                    if installed { Button("评论输入扩展") { open(extensionPanel:true) } }
                    if stickers { Button("评论贴纸包") { open(extensionPanel:false,stickerPanel:true) } }
                } label: {
                    Image(systemName:"textformat").frame(width:36,height:40)
                }
                .accessibilityLabel(stickers ? "评论排版、扩展与贴纸" : "评论排版与扩展")
                .accessibilityIdentifier(reply ? "reply-formatter" : "comment-formatter")
                .disabled(!allowed || panel != nil)
            } else if stickers {
                Button { open(extensionPanel:false,stickerPanel:true) } label: {
                    Image(systemName:"face.smiling").frame(width:36,height:40)
                }.buttonStyle(.borderless)
                .accessibilityLabel("评论贴纸包")
                .accessibilityIdentifier(reply ? "reply-sticker" : "comment-sticker")
                .disabled(!allowed || panel != nil)
            } else if enabled || installed {
                Button { open(extensionPanel:!enabled) } label: {
                    Image(systemName:"textformat").frame(width:36,height:40)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(enabled ? "评论智能排版" : "评论输入扩展")
                .accessibilityIdentifier(reply ? "reply-formatter" : "comment-formatter")
                .disabled(!allowed || panel != nil)
            }
        }
        .sheet(item:$panel,onDismiss:refocus) { visit in
            if visit.stickers,let source = visit.source,let pictures {
                NavigationStack {
                    BpxStickerPanel(page:source,pictures:pictures,current:{ owns(visit) },
                        attach:{ image,ids in attach(visit,image,expected:ids) },
                        original:visit.draft,undo:visit.undo,
                        commit:{ approved,undoing in applyExtension(visit,approved,undo:undoing) })
                }.id(visit.id)
            } else if let tools = visit.tools,let source = visit.source {
                BpxComposerPanel(catalog:tools,page:source,original:visit.draft,undo:visit.undo,
                    current:{ owns(visit) },commit:{ approved,undo in applyExtension(visit,approved,undo:undo) },
                    pictures:pictures,attach:{ image,ids in attach(visit,image,expected:ids) })
                    .id(visit.id)
            } else if !visit.stickers {
                BpxCommentFormatterPanel(original:visit.draft,undo:visit.undo,
                    commit:{ action,approved in apply(visit,action,approved) }).id(visit.id)
            }
        }
        .problem($issue)
        .onChange(of:scope) { invalidate() }
        .onChange(of:parent) { invalidate() }
        .onChange(of:reply) { invalidate() }
        .onChange(of:replyToName) { invalidate() }
        .onChange(of:revision) { invalidate() }
        .onChange(of:enabled) { invalidate() }
        .onChange(of:page) { invalidate() }
        .onChange(of:phase) { if phase == .background { invalidate() } }
        .onChange(of:allowed) { if !allowed { invalidate() } }
        .onChange(of:editor.version) {
            if let panel,!sameEditor(panel.editorVersion) { invalidate() }
            else if historyOwner != nil,!sameEditor(historyOwner) { invalidate() }
        }
    }
}

private struct BpxCommentFormatterPanel:View {
    typealias Policy = BpxCommentFormatterPolicy
    let original:Policy.Draft
    let undo:Policy.Draft?
    let commit:(Policy.Action,Policy.Draft)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var action:Policy.Action?

    private var preview:Policy.Preview? {
        action.map { Policy.preview($0,draft:original,undo:undo) }
    }
    private func key(_ item:Policy.Action) -> some View {
        Button { action = item } label: {
            Text(item.label).font(.subheadline).frame(maxWidth:.infinity,minHeight:36)
        }
        .buttonStyle(.bordered)
        .tint(action == item || item == .formatTimeline ? Color.accentColor : Color.secondary)
        .disabled(item == .undo && undo == nil)
        .accessibilityHint(Text(item.hint))
        .accessibilityIdentifier("comment-format-" + item.rawValue)
    }
    @ViewBuilder private func content(_ draft:Policy.Draft) -> some View {
        if draft.text.isEmpty { Text("空草稿").foregroundStyle(.secondary) }
        else { Text(verbatim:draft.text).fixedSize(horizontal:false,vertical:true).textSelection(.enabled) }
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8) {
                        ForEach(Policy.Action.allCases,id:\.rawValue) { item in key(item) }
                    }
                } footer: {
                    Text("只处理当前文字，不会改动图片或发布评论。最多可撤销 16 次连续排版。")
                }
                if let action,let preview {
                    Section(action.label + " · 预览") {
                        if let result = preview.replacement { content(result) }
                        else { Text(verbatim:preview.message).foregroundStyle(.secondary) }
                    }
                }
                Section("原草稿") { content(original) }
            }
            .navigationTitle("智能排版")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用到草稿") {
                        if let action,let result = preview?.replacement { commit(action,result) }
                    }.disabled(preview?.replacement == nil)
                }
            }
        }
        .presentationDetents([.medium,.large])
    }
}
