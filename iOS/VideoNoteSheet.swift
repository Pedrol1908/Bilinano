// GPL-3.0 · VideoNoteSection: the private video note editor.
import SwiftUI
import UIKit
import Network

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
    @State private var transfer:Movement?
    @State private var failedPart:Movement?
    @State private var publicJump:VideoNotePublic.Marker?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var preview = false
    @State private var sidePreview = false
    @State private var styles = VideoNoteStyles()
    @State private var selectionHistory = VideoNoteSelection.History()
    @State private var formatting = false
    @State private var editorJump:VideoNoteSelection.Bookmark?
    private struct Jump:Identifiable {
        let id = UUID()
        let index:Int
        let stamp:VideoNoteStamp
        let destination:VideoNotePlayback.Destination?
        var title = ""
        var failure:VideoNotePlayback.Unavailable? = nil
        var route:VideoNotePlayback.Route? = nil
        var marker:VideoNotePublic.Marker? = nil
        var media:VideoNoteMediaPolicy.Anchor? = nil
    }
    private struct Movement {
        let task:VideoNotePlayback.Transfer
        let request:Jump
        var title:String { "P\(task.number) · " + VideoNote.stamp(request.stamp.seconds) }
    }
    @State private var edits = VideoNoteDraftState()
    @State private var summaryToken = UUID()
    @State private var latest:FrameNotePolicy.Baseline?
    @State private var refreshing = false
    @State private var requiresRefresh = false
    @State private var reconnect = VideoNoteDraftState.Reconnect()
    private var unverified:Bool { requiresRefresh || edits.awaitingReceipt }
    @Environment(\.scenePhase) private var phase
    @State private var lease:FrameNotePolicy.Key?
    @State private var owner = UUID()
    @State private var baseline:FrameNotePolicy.Baseline?
    @State private var initial:VideoNoteDocument?
    @State private var lastFrame:FrameNotePolicy.Draft?
    @State private var conflict = false
    @State private var proposal:FrameNotePolicy.Resolution?
    @State private var applied:FrameNotePolicy.Resolution?
    @State private var discard = false
    @State private var confirmRemoval = false
    @State private var removalRequest:VideoNoteDraftState.Removal?
    @State private var retry = 0
    private var registry:FrameNoteSession { FrameNoteSession.shared }
    private var dirty:Bool { initial != nil && editor != initial }
    private var current:Bool {
        guard let lease else { return false }
        return !privateMode && registry.edits.owns(lease,owner:owner) && frameValid() && lease.aid == item.aid &&
            lease.scope.accepts(library.historyScope,loggedIn:library.account?.id) && !library.privacy.locked
    }
    private func finishEdit(keep:Bool = true) {
        guard let lease else { return }
        var retained = registry.edits.draft(lease)
        if !keep { retained = nil }
        else if let baseline,initial != nil {
            if dirty || edits.awaitingReceipt {
                var state = edits
                state.rememberSelection(selectionHistory,in:editor)
                retained = FrameNotePolicy.Pending(baseline:baseline,editor:editor,
                    last:lastFrame,fromSummary:fromSummary,state:state)
            } else { retained = nil }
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
    @Environment(\.openURL) private var openURL
    @AppStorage("privateMode") private var privateMode = false
    @State private var openingOfficial = false
    @State private var officialFailed = false
    @State private var loading = true
    @State private var forbid = false
    @State private var saved: VideoNoteDocument?
    @State private var cloudPreview:VideoNoteMediaPolicy.ReadOnly?
    @State private var originalLinks:[VideoNoteMediaPolicy.Reference] = []
    @State private var noteID: String?
    @State private var editor = VideoNoteDocument(title: "", blocks: [])
    @State private var issue: String?
    @State private var saving = false
    @State private var removing = false
    @State private var fromSummary = false
    @State private var publicFeed = VideoNotePublic.Feed()
    @State private var publicPage:Int? = 1
    @State private var publicIssue:String?
    @State private var publicRetry:Int?
    @State private var noteDetail: PublicVideoNote?
    @State private var noteAuthor:Media?
    private var loggedIn: Bool { library.account != nil }
    private var publicViewer:VideoNotePublic.Viewer? {
        let scope = library.historyScope
        guard item.aid > 0,frameValid(),!privateMode,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return nil }
        return .init(scope:scope,aid:item.aid,bv:item.bv,cid:item.cid)
    }
    private var canReadPublic:Bool { publicViewer != nil }
    private var publicRequest:VideoNotePublic.Request? {
        guard let viewer = publicViewer,let publicPage else { return nil }
        return .init(viewer:viewer,page:publicPage)
    }
    private var automaticRead:Bool {
        reconnect.canRead(active:current && phase == .active && !library.showLogin,
            unverified:requiresRefresh,awaitingReceipt:edits.awaitingReceipt,
            busy:loading || refreshing || saving || removing || formatting || openingOfficial ||
                transfer != nil || jump != nil || proposal != nil || noteDetail != nil || noteAuthor != nil ||
                discard || confirmRemoval || conflict || forbid)
    }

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
            .disabled(saving || removing || refreshing || transfer != nil || openingOfficial)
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
                        .disabled(!current || loading || forbid || saving || removing || refreshing || openingOfficial || transfer != nil || conflict || unverified ||
                                  !dirty || !VideoNoteEditor.hasBody(editor))
                }
            }
            .task(id:retry) { await load() }
            .task(id:lease) { if let lease { await watchNetwork(for:lease) } }
            .onChange(of:automaticRead) { _,ready in
                if ready {
                    Task { @MainActor in
                        guard automaticRead else { return }
                        await refreshNote()
                    }
                }
            }
            .task(id:publicRequest) {
                if let request = publicRequest { await loadPublic(request) }
            }
            .sheet(item:$noteDetail,onDismiss:finishPublicJump) { note in
                if let viewer = publicViewer,publicFeed.viewer == viewer,publicFeed.notes.contains(note) {
                    PublicNoteDetail(note:note,viewer:viewer,select:{ marker in
                        guard noteDetail == note,phase == .active,publicViewer == viewer,
                              marker.note == note,marker.viewer == viewer else { return }
                        publicJump = marker
                        noteDetail = nil
                    })
                }
            }
            .sheet(item:$noteAuthor) { author in
                if canReadPublic {
                    NavigationStack {
                        CatalogPage(parent:author).destinations()
                            .toolbar { ToolbarItem(placement:.cancellationAction) {
                                Button("返回笔记") { noteAuthor = nil }
                            } }
                    }
                }
            }
            .sheet(item:$proposal) { plan in
                if current { versionPreview(plan) }
            }
            .sheet(isPresented:$formatting,onDismiss:finishFormatting) {
                NoteSelectionEditor(editor:$editor,draft:$edits,history:$selectionHistory,currentTime:captureStamp,active:{
                    formatting && current && phase == .active && !loading && !saving &&
                        !removing && !refreshing && transfer == nil && !forbid
                },share:{ document in
                    guard !library.showLogin,CacheJob.validBV(item.bv) else { return nil }
                    return VideoNoteEditor.share(videoTitle:item.title,bvid:item.bv,document:document,isDraft:fromSummary)
                },livePreview:{ AnyView(previewBody($0)) },jump:selectStamp)
            }
            .alert(item:$jump) { request in
                if case let .part(_,number,seconds)? = request.destination {
                    let tip = (dirty || unverified ? "本次登录期间会保留草稿。" : "") +
                        (request.route?.explanation ?? "将切换至对应分 P。")
                    let text = request.title.isEmpty ? tip : request.title + "\n" + tip
                    return Alert(title:Text("跳转到 P\(number) · \(VideoNote.stamp(seconds))？"),
                        message:Text(text),primaryButton:.default(Text("跳转")) { follow(request) },
                        secondaryButton:.cancel(Text("取消")))
                }
                return Alert(title:Text("暂时无法跳转"),
                    message:Text((request.failure ?? .changed).rawValue),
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
                failedPart = transfer
            case .close:
                self.transfer = nil
                stopEditing()
            }
        }
        .onDisappear { cancelTransfer(); finishEdit() }
        .onChange(of:editor) {
            if let applied,editor != applied.document { self.applied = nil }
            if let failedPart,!contains(failedPart.request) { self.failedPart = nil }
        }
        .onChange(of:cloudPreview?.id) {
            if let jump,jump.media != nil,!contains(jump) { self.jump = nil }
            if let failedPart,failedPart.request.media != nil,!contains(failedPart.request) { self.failedPart = nil }
        }
        .onChange(of:edits.origins) {
            styles = .init()
            if !formatting { selectionHistory = .init() }
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { formatting = false } }
        .onChange(of:library.historyScope) { old,_ in
            proposal = nil
            applied = nil
            formatting = false
            publicJump = nil
            noteDetail = nil
            noteAuthor = nil
            registry.edits.invalidate(old)
            close()
        }
        .onChange(of:privateMode) {
            if privateMode {
                publicJump = nil
                noteDetail = nil
                noteAuthor = nil
                formatting = false
                stopEditing()
            }
        }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked {
                noteDetail = nil
                noteAuthor = nil
                proposal = nil
                applied = nil
                stopEditing()
            }
        }
        .onChange(of:item.key) { stopEditing() }
        .onChange(of:frameValid()) {
            if !frameValid() { stopEditing() }
        }
    }

    private var transferState:VideoNotePlayback.Transfer.State? {
        guard let transfer else { return nil }
        let engine = library.activeVideo
        return transfer.task.state(engine?.videoNoteSession(for:item),pending:engine?.pendingPartToken)
    }
    private func cancelTransfer() {
        guard let transfer else { return }
        self.transfer = nil
        if let engine = library.activeVideo,
           transfer.task.state(engine.videoNoteSession(for:item),pending:engine.pendingPartToken) == .preparing {
            engine.cancelPartRequest(transfer.task.token)
        }
    }
    private func contains(_ request:Jump) -> Bool {
        if let anchor = request.media {
            return request.marker == nil && anchor.operation == request.index && anchor.stamp == request.stamp &&
                current && publicViewer?.accepts(playback) == true &&
                cloudPreview?.accepts(anchor,key:lease,session:playback) == true
        }
        if let marker = request.marker {
            return marker.index == request.index && marker.stamp == request.stamp &&
                marker.accepts(playback,viewer:publicViewer,feed:publicFeed)
        }
        return current && editor.blocks.indices.contains(request.index) && editor.blocks[request.index] == .stamp(request.stamp)
    }
    private func retryFor(_ movement:Movement) -> VideoPartSwitchPolicy.Retry? {
        guard phase == .active,transfer == nil,!saving,!refreshing,!removing,
              failedPart?.task == movement.task,contains(movement.request),
              let engine = library.activeVideo,let retry = engine.partRetry,
              movement.task.canRetry(retry,current:engine.videoNoteSession(for:item),stamp:movement.request.stamp),
              VideoNotePlayback.destination(movement.request.stamp,current:movement.task.origin.cid,
                  duration:engine.surfaceDuration,parts:engine.parts) == movement.request.destination
        else { return nil }
        return retry
    }
    private func retryJump(_ movement:Movement,ticket:VideoPartSwitchPolicy.Retry) {
        guard ticket == retryFor(movement),let engine = library.activeVideo else { return }
        engine.retryPart(ticket)
        guard let token = engine.pendingPartToken,token != movement.task.token,
              engine.pendingPartCID == ticket.target else { return }
        failedPart = nil
        transfer = Movement(task:.init(origin:movement.task.origin,token:token,number:ticket.number),
                            request:movement.request)
    }
    private func status(_ transfer:Movement) -> String {
        guard let progress = library.activeVideo?.pendingPartProgress,progress.id == transfer.task.token else {
            return "正在载入"
        }
        return progress.stage.rawValue
    }
    @ViewBuilder private var transferBar:some View {
        if let transfer {
            HStack {
                ProgressView()
                VStack(alignment:.leading) {
                    Text(verbatim:transfer.title).monospacedDigit()
                    Text(status(transfer)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消跳转") { cancelTransfer() }
                    .accessibilityIdentifier("note-cancel-part")
            }.padding().background(.regularMaterial)
        } else if let failedPart {
            VStack(alignment:.leading,spacing:6) {
                Text("未跳转到 \(failedPart.title)，可以继续编辑。").font(.callout)
                HStack {
                    if let ticket = retryFor(failedPart) {
                        Button("重试此时间点") { retryJump(failedPart,ticket:ticket) }
                            .accessibilityIdentifier("note-retry-part")
                    }
                    Spacer()
                    Button("关闭提示") { self.failedPart = nil }
                }
            }.padding().background(.regularMaterial)
        }
    }

    private func editorForm(_ reading:VideoNoteReading,wide:Bool) -> some View {
            Form {
                if let cloudPreview,current,!library.showLogin,!loading,phase == .active {
                    Section {
                        NoteMediaReading(preview:cloudPreview,interactive:publicViewer?.accepts(playback) == true,
                                         title:stampTitle,select:selectCloudStamp).id(cloudPreview.id)
                    } header: { Text("云端原文 · 只读") } footer: {
                        Text("原文包含图片或特殊引用。修改请使用官方编辑器。此预览不会导入草稿。")
                    }
                }
                if loading {
                    Section { ProgressView() }
                } else if forbid || !loggedIn {
                    Section {
                        Text(VideoNoteEditor.emptyMessage(isLoggedIn: loggedIn, forbid: forbid)).font(.footnote)
                    }
                } else if baseline == nil || !current {
                    Section {
                        if cloudPreview == nil { Text(issue ?? "暂时无法读取私有笔记") }
                        Button(cloudPreview == nil ? "重试" : "重新读取云端笔记") { retry += 1 }
                    }
                } else {
                    if conflict || unverified { verification }
                    if let applied,canRestore(applied) {
                        Section {
                            Button("撤销本次版本选择",systemImage:"arrow.uturn.backward") { restoreChoice(applied) }
                                .accessibilityIdentifier("note-conflict-undo")
                        } footer: {
                            Text("继续编辑、提交或关闭笔记后，不能再撤销这次选择。")
                        }
                    }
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
                            Button("连续编辑与格式",systemImage:"textformat.size") { openFormatting() }
                                .accessibilityHint("可跨段输入、粘贴和替换文字，在光标或选区末尾插入时间点")
                                .accessibilityIdentifier("note-range-format")
                            ForEach(editor.lines(cloud:edits.origins)) { line in
                                if line.indices.count > 1 {
                                    DisclosureGroup {
                                        ForEach(line.indices,id:\.self) { index in editableRow(index) }
                                    } label: {
                                        VStack(alignment:.leading,spacing:6) {
                                            Text(inlineText(line,links:false))
                                            Text("展开编辑 \(line.indices.count) 个片段")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .accessibilityIdentifier("note-inline-line-\(line.id)")
                                } else { editableRow(line.id) }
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
                    if !originalLinks.isEmpty,!library.showLogin,phase == .active {
                        Section {
                            NoteReferences(items:originalLinks)
                        } header: { Text("原文链接") } footer: {
                            Text("这里显示载入时的链接和实际网址。可调整样式，修改链接文字或目标请使用官方编辑器。")
                        }
                    }
                    sharing
                    if dirty || conflict || unverified {
                        Section {
                            Button("放弃当前草稿",role:.destructive) { discard = true }
                                .confirmationDialog("放弃未保存的修改？",isPresented:$discard,titleVisibility:.visible) {
                                    Button("放弃草稿并关闭",role:.destructive) { finishEdit(keep:false); close() }
                                    Button("取消",role:.cancel) {}
                                }
                        }
                    }
                    if !conflict && !unverified {
                        Section {
                            Button(refreshing ? "正在读取" : "重新读取云端笔记") { Task { await refreshNote() } }
                                .accessibilityIdentifier("note-read-latest")
                            if noteID != nil && frameDraft == nil { removalControl }
                        }
                    }
                }
                if canReadPublic {
                    publicSection
                    if frameDraft == nil,draftInput == nil,aiSummary == nil,!privateMode { officialSection }
                }
            }
    }

    private var removal:VideoNoteDraftState.Removal? {
        guard current,phase == .active,!library.showLogin,let lease,let baseline,noteID == baseline.id,
              !forbid,!loading,!saving,!removing,!conflict,!refreshing,!unverified,!formatting,!openingOfficial,
              frameDraft == nil,transfer == nil else { return nil }
        return .init(key:lease,baseline:baseline,editor:editor,edits:edits)
    }

    private var removalControl:some View {
        Button(dirty ? "删除云端版，保留本机草稿" : "删除这条笔记",role:.destructive) {
            guard let removal else { return }
            removalRequest = removal
            confirmRemoval = true
        }
        .accessibilityIdentifier("note-delete-cloud")
        .confirmationDialog("确定删除云端私有笔记？",isPresented:$confirmRemoval,
                            titleVisibility:.visible,presenting:removalRequest) { request in
            Button("删除云端版",role:.destructive) {
                removalRequest = nil
                Task { await remove(request) }
            }
            Button("取消",role:.cancel) { removalRequest = nil }
        } message: { request in
            Text(request.keepsDraft
                ? "云端版将被删除。当前草稿只在本次登录会话中保留，重新保存会新建笔记。其他客户端的额外格式不随草稿复制。"
                : "将删除这条私有笔记，删除后无法撤销。")
        }
    }

    private var officialSection:some View {
        Section {
            Button {
                let scope = library.historyScope
                guard phase == .active,!openingOfficial,!loading,!saving,!removing,!refreshing,
                      transfer == nil,canReadPublic,!library.showLogin,
                      scope.accepts(library.historyScope,loggedIn:library.account?.id),
                      let url = VideoNoteEntry.official(aid:item.aid,loggedIn:loggedIn,privateMode:privateMode)
                else { return }
                let key = item.key
                officialFailed = false
                openingOfficial = true
                openURL(url) { accepted in
                    openingOfficial = false
                    guard scope == library.historyScope,item.key == key,frameValid() else { return }
                    // Keep an unsaved editor in the session. Opening it
                    // again loads the cloud baseline before any save.
                    if accepted { stopEditing() }
                    else { officialFailed = true }
                }
            } label: {
                Label(loggedIn ? "打开官方网页编辑器" : "登录后可用官方编辑器",systemImage:"safari")
            }
            .disabled(!loggedIn || loading || library.showLogin || phase != .active)
            .accessibilityIdentifier("note-official-editor")
            if officialFailed { Text("无法打开官方编辑器，请稍后重试。").font(.footnote) }
        } footer: {
            Text("上方为内置编辑器。官方网页可能需要重新登录，未保存的草稿仅保留在本次应用会话中，不会带到网页。")
        }
    }

    @ViewBuilder private var sharing:some View {
        if CacheJob.validBV(item.bv),current,phase == .active,!library.showLogin,!saving,!removing,!refreshing {
            let local = VideoNoteEditor.share(videoTitle:item.title,bvid:item.bv,document:editor,isDraft:fromSummary)
            let original = dirty && !conflict && !unverified ? saved : nil
            let cloud = original.flatMap { VideoNoteEditor.share(videoTitle:item.title,bvid:item.bv,document:$0) }
            // The editor action shares the current text. The original cloud
            // action must not pick up any unsaved draft or AI insertion.
            if local != nil || cloud != nil {
                Section {
                    if let local {
                        ShareLink(item:local.text,subject:Text(verbatim:local.subject)) {
                            Label(dirty ? "分享当前草稿" : "分享笔记正文",systemImage:"square.and.arrow.up")
                        }.accessibilityIdentifier("note-share-current")
                    }
                    if let cloud {
                        ShareLink(item:cloud.text,subject:Text(verbatim:cloud.subject)) {
                            Label("分享已保存的版本",systemImage:"doc.text")
                        }.accessibilityIdentifier("note-share-saved")
                    }
                } footer: {
                    Text("系统分享会包含笔记标题、正文和视频链接。分享不会保存或发布笔记。")
                }
            }
        }
    }

    @ViewBuilder private var publicSection:some View {
        if let viewer = publicViewer,publicFeed.viewer == nil || publicFeed.viewer == viewer {
            Section {
                ForEach(publicFeed.notes) { note in
                    PublicNoteListRow(note:note,open:{
                        if publicViewer == viewer,phase == .active,publicFeed.notes.contains(note) {
                            publicJump = nil
                            noteDetail = note
                        }
                    },author:{ person in
                        if publicViewer == viewer,phase == .active,publicFeed.notes.contains(note) { noteAuthor = person }
                    })
                    .onAppear {
                        if note.id == publicFeed.notes.last?.id,publicIssue == nil,publicPage == nil,
                           phase == .active,publicViewer == viewer {
                            publicPage = publicFeed.next
                        }
                    }
                }
                if publicPage != nil { ProgressView("正在读取公开笔记") }
                else {
                    if let publicIssue { Text(publicIssue).font(.footnote).foregroundStyle(.secondary) }
                    else if publicFeed.notes.isEmpty { Text("暂无公开笔记").foregroundStyle(.secondary) }
                    if let page = publicRetry ?? publicFeed.next {
                        Button(publicIssue == nil ? "加载更多" : "重试读取公开笔记") {
                            guard publicViewer == viewer,publicPage == nil,phase == .active,
                                  page == (publicRetry ?? publicFeed.next) else { return }
                            publicPage = page
                        }.accessibilityIdentifier("note-public-more")
                    }
                    if publicRetry != 1 {
                        Button("刷新公开笔记") {
                            guard publicViewer == viewer,publicPage == nil,phase == .active else { return }
                            publicPage = 1
                        }.accessibilityIdentifier("note-public-refresh")
                    }
                }
            } header: {
                Text(publicFeed.total > 0 ? "公开笔记 \(publicFeed.notes.count)/\(publicFeed.total)" : "公开笔记")
            } footer: {
                Text("点击作者查看个人空间，点击笔记查看原文。")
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
            let rows = Dictionary(uniqueKeysWithValues:reading.rows.map { ($0.id,$0) })
            ForEach(editor.lines()) { line in
                if line.indices.count > 1 {
                    Text(noteWebLinks(inlineText(line,links:true)))
                        .textSelection(.enabled)
                        .environment(\.openURL,OpenURLAction { url in
                            if VideoNoteClipboard.web(url.absoluteString) != nil { return .systemAction }
                            let prefix = "#note-stamp-"
                            guard url.absoluteString.hasPrefix(prefix),
                                  let index = Int(url.absoluteString.dropFirst(prefix.count)),
                                  line.indices.contains(index),editor.blocks.indices.contains(index),
                                  case .stamp(let stamp) = editor.blocks[index] else { return .discarded }
                            selectStamp(stamp,at:index)
                            return .handled
                        })
                } else if let row = rows[line.id] {
                    switch row.block {
                case .text(let value):
                    Text(noteWebLinks(NoteSelectionEditor.preview(value))).textSelection(.enabled)
                case .quote:
                    Text(noteWebLinks(AttributedString(row.text))).foregroundStyle(.secondary).padding(.leading,10)
                        .overlay(alignment:.leading) { Capsule().fill(.secondary.opacity(0.45)).frame(width:3) }
                        .textSelection(.enabled)
                case .stamp(let stamp):
                    Button { selectStamp(stamp,at:row.id) } label: {
                        Label(stampTitle(stamp),systemImage:"play.circle").font(.callout.monospacedDigit())
                    }.buttonStyle(.borderless)
                    }
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .accessibilityIdentifier("note-live-preview")
    }

    private var titleBinding: Binding<String> {
        Binding(get: { editor.title }, set: { editor.title = $0 })
    }

    private func inlineText(_ line:VideoNoteDocument.Line,links:Bool,in source:VideoNoteDocument? = nil) -> AttributedString {
        let document = source ?? editor
        var output = AttributedString()
        for index in line.indices where document.blocks.indices.contains(index) {
            switch document.blocks[index] {
            case .text(let text):
                NoteSelectionEditor.append(text,to:&output,lineStart:line.id == index)
            case .stamp(let stamp):
                var marker = AttributedString(stampTitle(stamp))
                marker.foregroundColor = Color.accentColor
                if links { marker.link = URL(string:"#note-stamp-\(index)") }
                output.append(marker)
            case .quote(let quote):output.append(AttributedString(quote.text))
            }
        }
        return output
    }
    private func editableRow(_ index:Int) -> some View {
        blockRow(index).swipeActions(allowsFullSwipe:false) {
            Button("移除",role:.destructive) {
                guard current,editor.blocks.indices.contains(index) else { return }
                editor.blocks.remove(at:index)
                edits.removeRow(index)
            }
        }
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
                    if row.runs.isEmpty {
                        styleMenu(row,at:index)
                    } else {
                        Button("选区格式",systemImage:"textformat") { openFormatting() }
                            .labelStyle(.iconOnly).frame(minWidth:40,minHeight:40)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("note-style-\(index)")
                    }
                }
            case .quote(_):
                TextField("引用", text: textBinding(index), axis: .vertical).lineLimit(1...6)
            }
        }
    }

    private func openFormatting() {
        guard current,phase == .active,!saving,!removing,!refreshing else { return }
        styles = .init()
        editorJump = nil
        formatting = true
    }
    private func finishFormatting() {
        defer { editorJump = nil }
        guard !formatting,current,phase == .active,!loading,!forbid,
              let marker = editorJump?.marker(in:VideoNoteSelection(editor)) else { return }
        selectStamp(marker.stamp,at:marker.id)
    }
    private func styleMenu(_ row:VideoNoteText,at index:Int) -> some View {
        let document = editor
        func perform(_ action:VideoNoteStyles.Action) {
            guard current,phase == .active,!saving,!removing,!refreshing,document == editor else { return }
            styles.apply(action,at:index,shown:row,to:&editor)
            selectionHistory = .init()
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
        let clock = VideoNote.stamp(stamp.seconds)
        let label = stamp.label.trimmed
        return prefix + "[" + (label.isEmpty || label == clock ? clock : label + " · " + clock) + "]"
    }

    private func selectStamp(_ stamp:VideoNoteStamp,at index:Int) {
        guard current,phase == .active,!saving,!removing,!refreshing,transfer == nil,
              editor.blocks.indices.contains(index),editor.blocks[index] == .stamp(stamp) else { return }
        // Present a cross-part confirmation only after the editor's sheet
        // has dismissed. Keep the parent draft and its original owner.
        if formatting {
            let shown = VideoNoteSelection(editor)
            guard let marker = shown.markers.first(where:{ $0.id == index && $0.stamp == stamp }),
                  let bookmark = VideoNoteSelection.Bookmark(marker.range,in:shown) else { return }
            editorJump = bookmark
            formatting = false
            return
        }
        routeStamp(stamp,at:index,marker:nil)
    }

    private func finishPublicJump() {
        guard let marker = publicJump else { return }
        publicJump = nil
        guard phase == .active,publicViewer == marker.viewer,!saving,!removing,!refreshing,transfer == nil else { return }
        guard marker.accepts(playback,viewer:publicViewer,feed:publicFeed) else {
            jump = Jump(index:marker.index,stamp:marker.stamp,destination:nil,failure:.changed)
            return
        }
        routeStamp(marker.stamp,at:marker.index,marker:marker)
    }
    private func selectCloudStamp(_ anchor:VideoNoteMediaPolicy.Anchor) {
        guard current,phase == .active,!loading,!forbid,!formatting,!openingOfficial,
              !saving,!removing,!refreshing,transfer == nil,publicViewer?.accepts(playback) == true,
              cloudPreview?.accepts(anchor,key:lease,session:playback) == true else { return }
        routeStamp(anchor.stamp,at:anchor.operation,marker:nil,media:anchor)
    }
    private func routeStamp(_ stamp:VideoNoteStamp,at index:Int,marker:VideoNotePublic.Marker?,
                            media:VideoNoteMediaPolicy.Anchor? = nil) {
        failedPart = nil
        guard let playback,let engine = library.activeVideo,engine.videoNoteSession(for:item) == playback else {
            jump = Jump(index:index,stamp:stamp,destination:nil,failure:.changed)
            return
        }
        switch VideoNotePlayback.resolve(stamp,current:playback.cid,duration:engine.surfaceDuration,parts:engine.parts) {
        case .failure(let reason):jump = Jump(index:index,stamp:stamp,destination:nil,failure:reason)
        case .success(let destination):
            var request = Jump(index:index,stamp:stamp,destination:destination,marker:marker,media:media)
            if case .current = destination { follow(request); return }
            guard playback.receiver == nil else {
                jump = Jump(index:index,stamp:stamp,destination:nil,failure:.receiver)
                return
            }
            request.title = engine.parts.first(where:{ $0.id == stamp.cid })?.title ?? ""
            request.route = engine.noteSource(stamp,item:item,session:playback)
            jump = request
        }
    }

    private func follow(_ request:Jump) {
        guard phase == .active,!saving,!removing,!refreshing,transfer == nil,
              contains(request) else { return }
        guard let playback,let destination = request.destination,let engine = library.activeVideo,
              engine.videoNoteSession(for:item) == playback,
              VideoNotePlayback.destination(request.stamp,current:playback.cid,duration:engine.surfaceDuration,
                  parts:engine.parts) == destination else {
            jump = Jump(index:request.index,stamp:request.stamp,destination:nil,failure:.changed)
            return
        }
        if case .part = destination,engine.noteSource(request.stamp,item:item,session:playback) != request.route {
            routeStamp(request.stamp,at:request.index,marker:request.marker,media:request.media)
            return
        }
        guard engine.followVideoNote(request.stamp,item:item,session:playback,destination:destination,route:request.route) else {
            jump = Jump(index:request.index,stamp:request.stamp,destination:nil,failure:.busy)
            return
        }
        failedPart = nil
        if case .part(let cid,let number,_) = destination,engine.pendingPartCID == cid,
           let token = engine.pendingPartToken,engine.videoNoteSession(for:item) == playback {
            // Preserve the focused draft and scroll position until the old
            // part releases ownership. No automatic save or retry.
            transfer = Movement(task:.init(origin:playback,token:token,number:number),request:request)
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
            case .text(var row):
                row.replaceText(value)
                editor.blocks[index] = .text(row)
                selectionHistory = .init()
            case .quote(var row):
                row.text = value
                editor.blocks[index] = .quote(row)
                selectionHistory = .init()
            case .stamp(var row): row.label = value; editor.blocks[index] = .stamp(row)
            }
        })
    }

    private func captureStamp() -> VideoNoteStamp? {
        guard current,item.cid > 0 else { return nil }
        let stamp:VideoNoteStamp
        if let timestampProvider {
            guard let playback,let engine = library.activeVideo,engine.videoNoteSession(for:item) == playback,
                  let position = timestampProvider(),position.cid == item.cid,
                  let captured = VideoNotePlayback.stamp(cid:position.cid,pages:engine.parts.map(\.id),
                                                         seconds:position.seconds) else {
                issue = "当前播放位置不可用，请稍后再试。"
                return nil
            }
            stamp = captured
        } else if let frameDraft { stamp = frameDraft.stamp }
        else {
            let seconds = max(0,time)
            stamp = VideoNoteStamp(seconds:seconds,cid:item.cid,index:summaryPart?.index ?? 0,
                cidCount:summaryPart?.count ?? 1,label:VideoNote.stamp(seconds))
        }
        return stamp
    }
    private func insertStamp() {
        guard let stamp = captureStamp() else { return }
        editor.blocks.append(.stamp(stamp))
        edits.addRow()
    }

    private func blank() -> VideoNoteDocument {
        VideoNoteDocument(title: item.title, blocks: [.text(VideoNoteText(text: ""))])
    }

    private func load() async {
        guard baseline == nil else { return }
        loading = true
        cloudPreview = nil
        defer { loading = false }
        issue = nil
        if playback == nil,canReadPublic { playback = library.activeVideo?.videoNoteSession(for:item) }
        guard loggedIn,!privateMode,!library.showLogin,let key = FrameNotePolicy.Key(scope:library.historyScope,aid:item.aid),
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
        let unsaved = registry.edits.draft(key)
        do {
            let remote = try await Service.shared.privateNoteSnapshot(key)
            guard current,!Task.isCancelled,lease == key else { return }
            openDraft(unsaved,remote:remote)
        } catch let preview as VideoNoteMediaPolicy.ReadOnly {
            guard current,!Task.isCancelled,lease == key else { return }
            if let unsaved { openDraft(unsaved,remote:nil) }
            protectCloud(preview)
        } catch {
            guard current,!Task.isCancelled,lease == key else { return }
            reconnect.readFailed(error)
            if (error as? VideoNoteError) == .forbidden { forbid = true }
            if !forbid,let unsaved {
                openDraft(unsaved,remote:nil)
                issue = "未能读取云端笔记。已恢复本机草稿，刷新核对后才能提交。"
            } else if !forbid,VideoNoteDraftState.mayStartOffline(error) {
                openDraft(nil,remote:.empty)
                requiresRefresh = true
                issue = "暂时连不上 B 站。可先写本机草稿，恢复连接时会尝试重新读取。退出账号或关闭应用后草稿不再保留。"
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
    private func protectCloud(_ preview:VideoNoteMediaPolicy.ReadOnly) {
        cloudPreview = preview
        requiresRefresh = true
        reconnect.clear()
        latest = nil
        conflict = false
        proposal = nil
        applied = nil
        removalRequest = nil
        confirmRemoval = false
        issue = baseline == nil ? preview.localizedDescription : "云端原文仅可阅读。本机草稿已保留，没有覆盖云端内容。"
    }
    private func adopt(_ remote:FrameNotePolicy.Baseline) {
        cloudPreview = nil
        originalLinks = VideoNoteMediaPolicy.references(remote.raw)
        proposal = nil
        applied = nil
        removalRequest = nil
        confirmRemoval = false
        styles = VideoNoteStyles()
        selectionHistory = .init()
        formatting = false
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

    // VideoNoteRepository loads this list even without a private note session.
    // Keep errors, cancellation and retry independent of the editor lease.
    private func loadPublic(_ request:VideoNotePublic.Request) async {
        let page = request.page
        guard !Task.isCancelled,request == publicRequest,page == 1 || page == publicFeed.next else { return }
        publicIssue = nil
        publicRetry = nil
        do {
            let data = try await Service.shared.publicVideoNotes(aid:request.viewer.aid,page:page)
            guard !Task.isCancelled,request == publicRequest else { return }
            // Do not replace previously loaded pages on a failed refresh.
            var updated = page == 1 ? VideoNotePublic.Feed() : publicFeed
            try updated.append(data,page:page,viewer:request.viewer)
            publicFeed = updated
        } catch {
            guard !Task.isCancelled,request == publicRequest else { return }
            publicIssue = error.localizedDescription
            publicRetry = page
        }
        publicPage = nil
    }

    // Conflict previews use the chosen document for both styling and
    // timestamp labels. A preview may not navigate or edit the live note.
    private func snapshot(_ document:VideoNoteDocument) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(verbatim:document.title).font(.headline)
            if !VideoNoteEditor.hasBody(document) {
                Text("空白笔记").foregroundStyle(.secondary)
            } else {
                ForEach(document.lines()) { line in
                    if case .quote(let value) = document.blocks[line.id] {
                        Text(verbatim:value.text).foregroundStyle(.secondary).padding(.leading,10)
                            .overlay(alignment:.leading) { Capsule().fill(.secondary.opacity(0.45)).frame(width:3) }
                    } else {
                        Text(inlineText(line,links:false,in:document))
                    }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    private var verification:some View {
        Section {
            if edits.removalID != nil {
                Text("云端删除结果待确认。刷新只读取云端状态，不会再次删除。").font(.footnote)
            } else {
                Text(conflict ? "云端笔记有新修改。请先对比两个版本，当前草稿仍保留在本机。" :
                    "暂时无法确认云端版本。刷新核对之前不会再次提交。").font(.footnote)
            }
            Button(refreshing ? "正在核对" : "刷新核对") { Task { await refreshNote() } }
                .accessibilityIdentifier("note-refresh-snapshot")
            if let latest,conflict {
                DisclosureGroup("查看云端版本") {
                    if let document = latest.saved {
                        snapshot(document)
                    } else { Text("云端目前没有私有笔记。") }
                }
                if !unverified,let initial {
                    if let added = edits.additions(editor:editor,initial:initial),
                       latest.saved?.blocks.suffix(added.count).elementsEqual(added) != true {
                        Button("预览追加本机新增段落") { propose(.tail,remote:latest) }
                            .accessibilityIdentifier("note-conflict-tail")
                    } else if baseline?.id != nil,baseline?.id == latest.id {
                        Button("尝试合并各自的修改") { propose(.merge,remote:latest) }
                            .accessibilityIdentifier("note-conflict-merge")
                    }
                    if VideoNoteEditor.hasBody(editor),editor != latest.saved {
                        Button(latest.saved == nil ? "预览以本机稿重新创建" : "预览保留两版") {
                            propose(.both,remote:latest)
                        }.accessibilityIdentifier("note-conflict-both")
                    }
                    Button(latest.saved == nil ? "预览空白笔记" : "预览仅使用云端版") { propose(.remote,remote:latest) }
                        .accessibilityIdentifier("note-conflict-remote")
                }
            }
        }
    }
    private var choosingVersion:Bool {
        current && phase == .active && conflict && !unverified && !forbid && !loading &&
            !refreshing && !saving && !removing && transfer == nil && !formatting
    }
    private func propose(_ choice:FrameNotePolicy.Resolution.Choice,remote:FrameNotePolicy.Baseline) {
        guard choosingVersion,let baseline,let initial,latest == remote else { return }
        let local = FrameNotePolicy.Pending(baseline:baseline,editor:editor,last:lastFrame,
            fromSummary:fromSummary,state:edits)
        guard let plan = FrameNotePolicy.Resolution.make(choice,before:local,initial:initial,
                                                        remote:remote,fallback:item.title) else {
            issue = choice == .merge
                ? "两版改动有重叠，或原段落位置已改变。请预览保留两版，再手动整理。"
                : "暂时无法完整保留这些段落，原稿未改动。请检查时间点和引用。"
            return
        }
        proposal = plan
    }
    private func versionPreview(_ plan:FrameNotePolicy.Resolution) -> some View {
        NavigationStack {
            Form {
                Section {
                    switch plan.choice {
                    case .remote:
                        Text("只使用这次读到的云端内容。确认后会替换当前本机稿。")
                    case .merge:
                        Text("只合并两边没有同时改写的原段落和标题。")
                    case .tail:
                        Text("在云端新版末尾追加本机新增的段落。")
                    case .both:
                        Text(plan.remote.saved == nil
                            ? "用本机内容准备一条新的私有笔记。"
                            : "前半部分保留云端新版，末尾附上完整本机正文。重复段落请在保存前手动整理。")
                        Text("复制部分保留已支持的样式和时间点。其他客户端的附加属性无法复制。")
                    }
                } footer: {
                    Text("本次只修改本机草稿。点击保存到 B 站时才会再次读取云端版本并提交。")
                }
                Section("选择后的草稿") {
                    snapshot(plan.document)
                }
                Section("选择前的版本") {
                    DisclosureGroup("本机草稿") { snapshot(plan.before.editor) }
                    if let remote = plan.remote.saved {
                        DisclosureGroup("云端版本") { snapshot(remote) }
                    }
                }
                Section {
                    Button(plan.choice == .remote ? "用云端版替换本机稿" : "用这个版本继续编辑",
                           role:plan.choice == .remote ? .destructive : nil) { applyChoice(plan) }
                        .disabled(!choosingVersion)
                        .accessibilityIdentifier("note-conflict-apply")
                }
            }
            .navigationTitle("预览笔记版本").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { proposal = nil }
                }
            }
        }
    }
    private func applyChoice(_ plan:FrameNotePolicy.Resolution) {
        guard choosingVersion,proposal?.id == plan.id,baseline == plan.before.baseline,latest == plan.remote,
              editor == plan.before.editor,edits.origins == plan.before.state?.origins else { return }
        adopt(plan.remote)
        editor = plan.document
        edits = plan.state
        if plan.choice != .remote {
            fromSummary = plan.before.fromSummary
            lastFrame = plan.before.last
        }
        applied = plan
        issue = "本机版本已更新，未向 B 站提交。"
    }
    private func canRestore(_ plan:FrameNotePolicy.Resolution) -> Bool {
        current && !conflict && !unverified && !saving && !removing && !refreshing &&
            transfer == nil && applied?.id == plan.id && baseline == plan.remote &&
            editor == plan.document && edits.origins == plan.state.origins
    }
    private func restoreChoice(_ plan:FrameNotePolicy.Resolution) {
        guard phase == .active,canRestore(plan),let previous = plan.before.state else { return }
        adopt(plan.before.baseline)
        editor = plan.before.editor
        edits = previous
        fromSummary = plan.before.fromSummary
        lastFrame = plan.before.last
        latest = plan.remote
        conflict = true
        issue = "已恢复选择前的本机草稿，云端没有改动。"
    }
    private func finishRemoval(confirmed:Bool) {
        let local = VideoNoteDraftState.afterPrivateNoteDeleted(editor:editor,saved:saved)
        let summary = fromSummary,frame = lastFrame
        // Do not inherit old row indices, the deletion ticket, undo or
        // append tokens when creating a note after the cloud copy is gone.
        adopt(.empty)
        if let local {
            editor = local
            edits = VideoNoteDraftState(local)
            fromSummary = summary
            lastFrame = frame
        }
        let message = confirmed ? "云端笔记已删除。" : "重新读取时未发现云端笔记。"
        issue = local == nil ? message : message + "已保留本机修改，保存时将新建笔记。"
    }

    private func reconcile(_ remote:FrameNotePolicy.Baseline) {
        guard let baseline else { return }
        cloudPreview = nil
        requiresRefresh = false
        if let submitted = edits.submitted,let saved = remote.saved,
           (baseline.id == nil || baseline.id == remote.id),
           submitted == saved {
            if let verified = edits.afterVerifiedSave(baseline:baseline,remote:remote,editor:editor) {
                let ai = fromSummary,frame = lastFrame
                adopt(remote)
                editor = verified.document
                edits = verified.state
                lastFrame = frame
                fromSummary = ai && editor != saved
                issue = editor == saved ? "已核对，云端已保存这份笔记。" :
                    "已确认上次保存成功。之后的本机修改仍未提交。"
            } else {
                // The submitted rows themselves were edited. Keep the local
                // version for comparison and prohibit an automatic merge.
                edits.submitted = nil
                latest = remote
                conflict = true
                issue = "上次保存已成功，当前草稿含后续改动。请先对比云端版本。"
            }
            return
        }
        let update = edits.refresh(baseline:baseline,remote:remote,editor:editor,changed:dirty)
        edits.removalID = nil
        edits.submitted = nil
        conflict = update == .conflict
        latest = conflict ? remote : nil
        switch update {
        case .removed:finishRemoval(confirmed:false)
        case .stillPresent:issue = "云端笔记仍在，未再次删除。本机内容已保留。"
        case .current:issue = dirty ? "已核对云端版本，保留本机修改。" : "当前已是最新版本。"
        case .adopt:
            adopt(remote)
            issue = remote.saved == nil ? "云端目前没有私有笔记。" : "已读取云端最新版本。"
        case .conflict:issue = "云端已变化，已停止覆盖。"
        }
    }
    // The monitor is scoped to this editor lease. Only an observed
    // offline -> online transition can trigger a single snapshot read.
    private func watchNetwork(for key:FrameNotePolicy.Key) async {
        guard current,lease == key,!Task.isCancelled else { return }
        let monitor = NWPathMonitor()
        let events = AsyncStream<Bool>.makeStream()
        let continuation = events.continuation
        monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
        monitor.start(queue:DispatchQueue(label:"Bilinano.VideoNoteConnectivity"))
        defer { monitor.cancel(); continuation.finish() }
        for await connected in events.stream {
            guard !Task.isCancelled,current,lease == key else { return }
            reconnect.path(connected)
        }
    }
    private func refreshNote() async {
        guard let key = lease,current,!loading,!refreshing,!saving,!removing,phase == .active,
              !forbid,!openingOfficial,!library.showLogin,!formatting,transfer == nil,proposal == nil else { return }
        reconnect.clear()
        refreshing = true
        defer { refreshing = false }
        do {
            let remote = try await Service.shared.privateNoteSnapshot(key)
            guard current,!Task.isCancelled,lease == key,phase == .active,!library.showLogin else { return }
            reconcile(remote)
        } catch let preview as VideoNoteMediaPolicy.ReadOnly {
            guard current,lease == key,!Task.isCancelled else { return }
            protectCloud(preview)
        } catch {
            guard current,lease == key,!Task.isCancelled else { return }
            reconnect.readFailed(error)
            requiresRefresh = true
            issue = "核对失败，本机草稿已保留。请稍后再次刷新。"
        }
    }

    private func unchanged(_ key:FrameNotePolicy.Key) async throws -> Bool {
        let latest:FrameNotePolicy.Baseline
        do { latest = try await Service.shared.privateNoteSnapshot(key) }
        catch let preview as VideoNoteMediaPolicy.ReadOnly {
            guard current,lease == key,!Task.isCancelled else { return false }
            protectCloud(preview)
            return false
        }
        guard current,phase == .active,!Task.isCancelled,lease == key,!library.showLogin,let baseline else { return false }
        guard VideoNoteDraftState.sameVersion(latest,baseline) else {
            self.latest = latest
            conflict = true
            issue = "云端笔记已变化，已停止操作。请比较两个版本，选择要保留的内容。"
            return false
        }
        return true
    }
    private func save() async {
        guard current,let key = lease,let baseline,!loading,!forbid,!saving,!removing,!conflict,
              phase == .active,!refreshing,!unverified,dirty,VideoNoteEditor.hasBody(editor) else { return }
        applied = nil
        saving = true
        defer { saving = false }
        do {
            let snapshot = editor,origins = edits.origins
            let clean = try edits.normalized(editor)
            var document = clean.document
            if document.title.trimmed.isEmpty { document.title = item.title }
            let encoded = try baseline.encode(document,origins:clean.origins)
            let submitted = VideoNoteCodec.decode(title:document.title,content:encoded.content)
            guard submitted.blocks.count == document.operations.document.blocks.count else {
                throw Failure("笔记格式无法完整保存，本机草稿已保留")
            }
            let payload = VideoNotePayload(aid:key.aid,noteID:baseline.id,title:document.title,
                summary:encoded.summary,content:encoded.content,tags:encoded.tags,
                contentLength:encoded.contentLength,publish:false)
            guard try await unchanged(key) else { return }
            guard snapshot == editor,origins == edits.origins else {
                issue = "本机草稿刚刚发生变化，请确认后再保存。"
                return
            }
            edits.submitted = submitted
            let id = try await Service.shared.commitPrivateNote(payload,key:key)
            guard current,lease == key else { return }
            let summary = fromSummary
            let remote = FrameNotePolicy.Baseline(id:id,saved:submitted,raw:encoded.content)
            guard snapshot == editor,origins == edits.origins else {
                reconcile(remote)
                return
            }
            adopt(remote)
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

    private func remove(_ request:VideoNoteDraftState.Removal) async {
        guard request == removal else {
            if current { issue = "笔记或编辑状态已变化，未删除云端笔记。" }
            return
        }
        let key = request.key
        applied = nil
        removing = true
        defer { removing = false }
        do {
            guard try await unchanged(key) else { return }
            guard baseline == request.baseline,noteID == request.noteID,
                  editor == request.editor,edits.origins == request.origins,!edits.awaitingReceipt else {
                issue = "本机草稿已变化，未删除云端笔记。"
                return
            }
            edits.removalID = request.noteID
            try await Service.shared.removePrivateNote(request.noteID,key:key)
            guard current,lease == key else { return }
            finishRemoval(confirmed:true)
        } catch {
            guard current,lease == key else { return }
            issue = edits.removalID == nil ? error.localizedDescription :
                "暂时无法确认删除结果，已保留当前内容。请刷新云端状态。"
        }
    }
}
// VideoNoteEditorField and VideoNoteEditorToolbar use the same document
// for typing, selection, format changes, clipboard and timestamp insertion.
@MainActor private final class NoteSelectionKeyboard {
    weak var view:UITextView?
    func finish() {
        guard let view else { return }
        if view.markedTextRange != nil { view.unmarkText() }
        view.resignFirstResponder()
    }
}
private struct NoteSelectionEditor:View {
    @Binding var editor:VideoNoteDocument
    @Binding var draft:VideoNoteDraftState
    @Binding var history:VideoNoteSelection.History
    let currentTime:() -> VideoNoteStamp?
    let active:() -> Bool
    let share:(VideoNoteDocument) -> VideoNoteEditor.Share?
    let livePreview:(VideoNoteReading) -> AnyView
    let jump:(VideoNoteStamp,Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var panels = VideoNoteSelection.Panels()
    @State private var focus:VideoNoteSelection.Bookmark?
    @State private var refocus = false
    @State private var range = NSRange(location:0,length:0)
    @State private var warning:String?
    @State private var composing = false
    @State private var keyboard = NoteSelectionKeyboard()
    @FocusState private var editingTitle:Bool
    @State private var typing = VideoNoteSelection.Typing()
    @State private var linkRequest:VideoNoteClipboard.LinkRequest?
    @State private var showingLink = false
    @State private var address = ""
    private struct QuoteEdit:Identifiable {
        let quote:VideoNoteSelection.Quotation
        let shown:VideoNoteSelection
        let selection:NSRange
        var id:Int { quote.id }
    }
    @State private var quoteEdit:QuoteEdit?
    @State private var quoteText = ""
    @State private var quoteWarning:String?

    static func append(_ row:VideoNoteText,to output:inout AttributedString,lineStart:Bool) {
        if !lineStart,row.segments.first?.formats.contains(.list) == true {
            // A cloud bullet can live on the last fragment even
            // though the visual marker belongs at the line start.
            let start = output.characters.lastIndex(where:{ $0.isNewline }).map {
                output.characters.index(after:$0)
            } ?? output.startIndex
            output.insert(AttributedString("• "),at:start)
        }
        output.append(preview(row,lineStart:lineStart))
    }
    static func preview(_ row:VideoNoteText,lineStart initial:Bool = true) -> AttributedString {
        var result = AttributedString()
        var lineStart = initial
        for part in row.segments {
            let flags = part.formats
            var string = ""
            for character in part.text {
                if lineStart,flags.contains(.list),!character.isNewline { string += "• " }
                string.append(character)
                lineStart = character.isNewline
            }
            var text = AttributedString(string)
            var font = Font.body
            if flags.contains(.bold) { font = font.bold() }
            if flags.contains(.italic) { font = font.italic() }
            text.font = font
            if flags.contains(.underline) { text.underlineStyle = Text.LineStyle(pattern:.solid) }
            if flags.contains(.strike) { text.strikethroughStyle = Text.LineStyle(pattern:.solid) }
            if flags.contains(.highlight) {
                text.backgroundColor = Color(red:1,green:243.0/255,blue:89.0/255)
                text.foregroundColor = Color.black
            }
            result.append(text)
        }
        return result
    }
    private func restore(redo:Bool) {
        guard active(),!composing,let prior = history.restore(&editor,draft:&draft,redo:redo) else { return }
        typing = .init()
        warning = nil
        range = prior
    }
    private func insert(_ shown:VideoNoteSelection) {
        guard active(),!composing,shown.source == editor.blocks else { return }
        guard let stamp = currentTime() else {
            warning = "当前播放位置不可用，请稍后重试。"
            return
        }
        guard let next = history.insert(stamp,range:range,shown:shown,editor:&editor,draft:&draft) else {
            warning = "正文或选区已变化，请重新选择插入位置。"
            return
        }
        warning = nil
        range = next
    }
    private func replace(_ edit:VideoNoteSelection.Edit,_ shown:VideoNoteSelection) -> VideoNoteSelection.Replacement? {
        guard active(),editor.blocks == shown.source else { return nil }
        guard let result = history.replace(edit,shown:shown,editor:&editor,draft:&draft,typing:typing) else {
            if edit.clipboard,edit.valid(in:shown.string),
               (shown.string as NSString).substring(with:edit.range).utf8.elementsEqual(edit.text.utf8) {
                warning = nil
            } else if edit.clipboard,edit.text.contains("[") {
                warning = "无法原样保留选区中的时间点。请按原顺序选中完整标签，或将内容粘贴到空白处。"
            } else {
                warning = edit.text.contains("\u{fffc}") ? "请粘贴文字，笔记正文不支持附件。" :
                    "这里的引用或时间点是独立片段，请在段落编辑中修改。"
            }
            return nil
        }
        typing = .init()
        range = result.cursor
        if result.copiedMarkers > 0 {
            warning = "已粘贴 \(result.copiedMarkers) 个可跳转时间点。未匹配的标签按文字保留。"
        } else {
            warning = result.protected ? "已替换选中的正文，保留了引用和时间点。" : nil
        }
        return result
    }
    private func requestLink(_ shown:VideoNoteSelection) {
        guard active(),!composing,shown.source == editor.blocks else { return }
        linkRequest = .init(shown:shown,range:range)
        address = ""
        keyboard.finish()
        showingLink = true
    }
    private func insertLink() {
        defer { linkRequest = nil; address = "" }
        guard active(),!composing,let request = linkRequest else { return }
        guard let edit = request.insertion(address,current:editor) else {
            warning = "请输入完整的网页地址，并将光标放在可编辑的正文中。"
            return
        }
        _ = replace(edit,request.shown)
    }
    private func format(_ style:VideoNoteStyles.Format,in shown:VideoNoteSelection) {
        guard active(),!composing,shown.source == editor.blocks else { return }
        warning = nil
        if range.length == 0,style != .list || shown.listed(range) == nil {
            typing.toggle(style,at:range,in:shown)
        } else if history.toggle(style,range:range,shown:shown,editor:&editor) {
            typing.paragraphChanged(range,from:shown,to:VideoNoteSelection(editor))
        }
    }
    private func timestampName(_ stamp:VideoNoteStamp) -> String {
        let prefix = stamp.cidCount > 1 && (0..<stamp.cidCount).contains(stamp.index)
            ? "P\(stamp.index+1) · " : ""
        let time = VideoNote.stamp(stamp.seconds)
        return prefix + (stamp.label == time ? time : stamp.label + " · " + time)
    }
    private func change(_ marker:VideoNoteSelection.Marker,in shown:VideoNoteSelection,remove:Bool) {
        guard active(),!composing,shown.source == editor.blocks,shown.marker(at:range) == marker else { return }
        let position:VideoNoteStamp?
        if remove { position = nil }
        else {
            guard let now = currentTime() else { warning = "暂时无法读取当前播放位置。"; return }
            guard now.cid == marker.stamp.cid else {
                warning = "此时间点属于其他分 P。请切到对应分 P 后再更新。"
                return
            }
            guard now.seconds != marker.stamp.seconds else { warning = "时间点与当前进度相同。"; return }
            position = now
        }
        guard let next = history.changeMarker(marker,current:position,shown:shown,editor:&editor,draft:&draft) else { return }
        typing = .init()
        range = next
        warning = remove ? "已移除时间点，可撤销。" : nil
    }
    @ViewBuilder private func markerMenu(_ shown:VideoNoteSelection) -> some View {
        let markers = shown.markers
        if !markers.isEmpty {
            Menu {
                ForEach(Array(markers.enumerated()),id:\.element.id) { index,marker in
                    Button("\(index+1) · " + timestampName(marker.stamp)) {
                        guard active(),!composing,editor.blocks == shown.source else { return }
                        warning = nil
                        typing = .init()
                        range = marker.range
                    }
                }
            } label: { Image(systemName:"clock.arrow.circlepath").frame(minWidth:36,minHeight:40) }
            .disabled(composing)
            .accessibilityLabel("在正文中定位时间点")
            .accessibilityIdentifier("note-marker-index")
        }
    }
    private func quoteEditor(_ request:QuoteEdit) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text:$quoteText).frame(minHeight:140)
                        .accessibilityIdentifier("note-edit-quote-text")
                } footer: {
                    Text("保留引用格式和原有位置。修改仅应用到草稿，可以撤销。")
                    if let quoteWarning { Text(quoteWarning).foregroundStyle(.red) }
                }
            }
            .navigationTitle("编辑引用").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { quoteEdit = nil } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用") {
                        guard active(),!composing,let next = history.editQuote(request.quote,text:quoteText,
                            selection:request.selection,shown:request.shown,editor:&editor,draft:draft) else {
                            quoteWarning = "内容不可用或草稿已变化。请返回正文重新选择引用。"
                            return
                        }
                        typing = .init()
                        warning = nil
                        range = next
                        quoteEdit = nil
                    }.disabled(quoteText.trimmed.isEmpty || quoteText == request.quote.text)
                }
            }
        }.interactiveDismissDisabled(quoteText != request.quote.text)
    }
    @ViewBuilder private func timestampActions(_ shown:VideoNoteSelection) -> some View {
        if let marker = shown.marker(at:range) {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:14) {
                    Text(timestampName(marker.stamp)).font(.footnote.monospacedDigit())
                    Button("跳到视频",systemImage:"play.circle") {
                        guard active(),!composing,shown.source == editor.blocks,shown.marker(at:range) == marker else { return }
                        history.remember(range,in:shown)
                        keyboard.finish()
                        jump(marker.stamp,marker.id)
                    }.accessibilityIdentifier("note-selected-marker-jump")
                    Button("改为当前进度",systemImage:"clock.arrow.2.circlepath") {
                        change(marker,in:shown,remove:false)
                    }.accessibilityIdentifier("note-marker-update")
                    Button("移除时间点",systemImage:"trash",role:.destructive) {
                        change(marker,in:shown,remove:true)
                    }.accessibilityIdentifier("note-marker-remove")
                }.frame(minHeight:40)
            }.padding(.horizontal).disabled(composing)
        } else if let quote = shown.quotation(at:range) {
            Button("编辑这段引用",systemImage:"text.quote") {
                guard active(),!composing,shown.source == editor.blocks else { return }
                let selection = range
                keyboard.finish()
                quoteText = quote.text
                quoteWarning = nil
                quoteEdit = QuoteEdit(quote:quote,shown:shown,selection:selection)
            }.disabled(composing).padding(.horizontal).accessibilityIdentifier("note-edit-quote")
        } else {
            Button(range.length == 0 ? "在光标处插入当前时间点" : "在选区末尾插入当前时间点",
                   systemImage:"clock.badge.plus") { insert(shown) }
                .disabled(composing)
                .padding(.horizontal)
                .accessibilityIdentifier("note-range-timestamp")
        }
    }
    private func jumpButton(_ link:VideoNoteReading.Link,in shown:VideoNoteSelection) -> some View {
        Button {
            guard active(),!composing,editor.blocks == shown.source else { return }
            history.remember(range,in:shown)
            keyboard.finish()
            jump(link.stamp,link.id)
        } label: {
            Label(timestampName(link.stamp),systemImage:"play.circle")
                .font(.footnote.monospacedDigit()).lineLimit(2)
        }
        .buttonStyle(.bordered).disabled(composing)
        .accessibilityHint("暂存笔记并返回视频，切换分 P 前会先询问")
        .accessibilityIdentifier("note-editor-jump-\(link.id)")
    }
    // VideoNoteSidePanel / VideoNoteTimestampChips share the current
    // document, including unsaved markers and changes made by undo / redo.
    private func panel(_ reading:VideoNoteReading,in shown:VideoNoteSelection) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("连续编辑侧栏",selection:$panels.sidePreview) {
                Text("时间点").tag(false)
                Text("实时预览").tag(true)
            }.pickerStyle(.segmented).disabled(composing)
                .accessibilityIdentifier("note-editor-side-tabs")
            ScrollView {
                if panels.sidePreview { livePreview(reading).disabled(composing) }
                else if reading.links.isEmpty {
                    Text("插入当前时间点后，可从这里跳回视频。").font(.callout).foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(reading.links) { link in jumpButton(link,in:shown) }
                    }
                }
            }
            Divider()
            Text("正文 \(reading.count) 字符").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal,12).frame(width:260)
        .accessibilityIdentifier("note-editor-side-panel")
    }
    private func workspace(_ shown:VideoNoteSelection,reading:VideoNoteReading,
                           enabled:Set<VideoNoteStyles.Format>?,wide:Bool) -> some View {
        let hidden = panels.hidesEditor(wide:wide,composing:composing)
        return HStack(spacing:0) {
            // Keep the UITextView mounted to retain selection, scroll offset
            // and native input state when switching to the compact preview.
            ZStack(alignment:.topLeading) {
                NoteSelectionSurface(shown:shown,selection:$range,composing:$composing,keyboard:keyboard,
                    typing:range.length == 0 ? enabled : nil,active:{ !hidden && active() },
                    restore:restore,commit:replace)
                    .accessibilityIdentifier("note-selectable-body")
                    .onAppear {
                        if let saved = history.selection(in:shown) ?? draft.resumeSelection?.restore(in:shown) {
                            range = saved
                        }
                    }
                    .onChange(of:range) { _,next in
                        typing.retain(next)
                        if active(),!composing { history.remember(next,in:shown) }
                    }
                    .onChange(of:editor.blocks) {
                        if active(),!composing { history.remember(range,in:shown) }
                    }
                    .opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
                if hidden {
                    ScrollView { livePreview(reading).padding() }
                        .accessibilityIdentifier("note-editor-preview")
                }
            }
            if wide { Divider(); panel(reading,in:shown) }
        }
        .onChange(of:editor) { panels.edited(wide:wide) }
        .onChange(of:composing) { _,marked in
            if marked { panels.edited(wide:wide) }
        }
        .onChange(of:hidden) { _,visiblePreview in
            if visiblePreview {
                focus = VideoNoteSelection.Bookmark(range,in:shown)
                refocus = keyboard.view?.isFirstResponder == true
                keyboard.finish()
            } else {
                defer { focus = nil; refocus = false }
                guard active(),!composing,let selection = focus?.restore(in:shown) else { return }
                range = selection
                if refocus { keyboard.view?.becomeFirstResponder() }
            }
        }
    }
    private func pane(_ shown:VideoNoteSelection,wide:Bool) -> some View {
        let reading = VideoNoteReading(editor)
        let previewing = panels.hidesEditor(wide:wide,composing:composing)
        let enabled = range.length == 0 ? typing.current(range,in:shown) : shown.active(range)
        let listed = shown.listed(range)
        let count = shown.ranges(range).count
        return VStack(alignment:.leading,spacing:8) {
                if !previewing {
                    TextField("标题",text:$editor.title)
                        .focused($editingTitle).submitLabel(.done)
                        .onSubmit { editingTitle = false }
                        .font(.headline).textFieldStyle(.roundedBorder)
                        .disabled(!active() || composing)
                        .accessibilityIdentifier("note-range-title")
                        .padding(.horizontal)
                }
                HStack {
                    if !wide {
                        Button(previewing ? "继续编辑" : "预览",systemImage:previewing ? "pencil" : "eye") {
                            guard active(),!composing else { return }
                            editingTitle = false
                            panels.compactPreview.toggle()
                        }
                        .disabled(composing).accessibilityIdentifier("note-editor-preview-toggle")
                    }
                    Text(count == 0 || previewing ? "\(reading.count) 字符" : "已选 \(count) 段")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if !previewing {
                        markerMenu(shown)
                        Button("全选") {
                            guard active(),!composing else { return }
                            range = NSRange(location:0,length:shown.string.utf16.count)
                        }.disabled(composing)
                        Button("收起键盘",systemImage:"keyboard.chevron.compact.down") {
                            editingTitle = false
                            keyboard.finish()
                        }
                            .labelStyle(.iconOnly)
                    }
                }.padding(.horizontal)
                workspace(shown,reading:reading,enabled:enabled,wide:wide)
                if !wide,!reading.links.isEmpty {
                    ScrollView(.horizontal,showsIndicators:false) {
                        LazyHStack(spacing:8) {
                            ForEach(reading.links) { link in jumpButton(link,in:shown) }
                        }.padding(.horizontal)
                    }.fixedSize(horizontal:false,vertical:true)
                }
                if let warning {
                    Text(warning).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                }
                if !previewing {
                timestampActions(shown)
                Divider()
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:4) {
                        ForEach(VideoNoteStyles.Format.allCases,id:\.self) { format in
                            let selected = format == .list ? (listed ?? (enabled?.contains(.list) == true)) :
                                enabled?.contains(format) == true
                            Button {
                                self.format(format,in:shown)
                            } label: {
                                Image(systemName:format.icon).frame(width:44,height:44)
                                    .background(selected ? Color.accentColor.opacity(0.18) : Color.clear,
                                                in:.rect(cornerRadius:9))
                            }
                            .disabled(enabled == nil || composing)
                            .accessibilityLabel(format.rawValue)
                            .accessibilityValue(selected ? "已启用" : "未全部启用")
                            .accessibilityIdentifier("note-range-"+format.icon)
                        }
                        Button { requestLink(shown) } label: {
                            Image(systemName:"link").frame(width:44,height:44)
                        }
                        .disabled(composing || enabled == nil)
                        .accessibilityLabel("插入网页链接")
                        .accessibilityIdentifier("note-range-web-link")
                    }
                }.padding(.horizontal)
                Text(range.length == 0 ? "先选格式再输入，或长按选中文字后改格式。" : "跨段替换保留引用和时间点。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal).padding(.bottom,8)
                }
            }
            .navigationTitle("连续编辑").navigationBarTitleDisplayMode(.inline)
            .sheet(item:$quoteEdit,onDismiss:{ quoteText = ""; quoteWarning = nil }) { quoteEditor($0) }
            .alert("插入网页链接",isPresented:$showingLink) {
                TextField("https://",text:$address).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("取消",role:.cancel) { linkRequest = nil; address = "" }
                Button("插入") { insertLink() }.disabled(VideoNoteClipboard.web(address) == nil)
            } message: {
                Text("网址将写在光标处或所选文字之后，可在笔记预览中点开。")
            }
            .toolbar {
                ToolbarItemGroup(placement:.topBarLeading) {
                    Button("撤销",systemImage:"arrow.uturn.backward") { restore(redo:false) }
                        .keyboardShortcut("z",modifiers:.command)
                        .disabled(previewing || editingTitle || composing || !history.canUndo(editor))
                        .accessibilityIdentifier("note-range-undo")
                    Button("重做",systemImage:"arrow.uturn.forward") { restore(redo:true) }
                        .keyboardShortcut("z",modifiers:[.command,.shift])
                        .disabled(previewing || editingTitle || composing || !history.canRedo(editor))
                        .accessibilityIdentifier("note-range-redo")
                }
                ToolbarItem(placement:.topBarTrailing) {
                    if active(),let current = share(editor) {
                        ShareLink(item:current.text,subject:Text(verbatim:current.subject)) {
                            Label("分享当前草稿",systemImage:"square.and.arrow.up")
                        }
                        .labelStyle(.iconOnly)
                        .disabled(editingTitle || composing || quoteEdit != nil || showingLink)
                        .accessibilityIdentifier("note-range-share")
                    }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { editingTitle = false; keyboard.finish(); dismiss() }
                }
            }
    }
    var body:some View {
        NavigationStack {
            GeometryReader { size in
                pane(VideoNoteSelection(editor),wide:size.size.width >= 600 && !typeSize.isAccessibilitySize)
            }
        }.presentationDetents([.large]).interactiveDismissDisabled(composing)
    }
}

private struct NoteSelectionSurface:UIViewRepresentable {
    let shown:VideoNoteSelection
    @Binding var selection:NSRange
    @Binding var composing:Bool
    let keyboard:NoteSelectionKeyboard
    let typing:Set<VideoNoteStyles.Format>?
    let active:() -> Bool
    let restore:(Bool) -> Void
    let commit:(VideoNoteSelection.Edit,VideoNoteSelection) -> VideoNoteSelection.Replacement?
    @Environment(\.dynamicTypeSize) private var typeSize
    // UITextView's hardware shortcuts would otherwise restore the native
    // text transaction without its CID, formats or Quill source row map.
    @MainActor final class BodyView:UITextView {
        var restore:((Bool) -> Void)?
        override var keyCommands:[UIKeyCommand]? {
            guard markedTextRange == nil,restore != nil else { return super.keyCommands }
            let undo = UIKeyCommand(input:"z",modifierFlags:.command,action:#selector(step(_:)))
            let redo = UIKeyCommand(input:"z",modifierFlags:[.command,.shift],action:#selector(step(_:)))
            undo.wantsPriorityOverSystemBehavior = true
            redo.wantsPriorityOverSystemBehavior = true
            let other = (super.keyCommands ?? []).filter { command in
                command.input != "z" || (command.modifierFlags != .command && command.modifierFlags != [.command,.shift])
            }
            return [undo,redo]+other
        }
        @objc private func step(_ command:UIKeyCommand) {
            guard markedTextRange == nil else { return }
            restore?(command.modifierFlags.contains(.shift))
        }
    }
    @MainActor final class Coordinator:NSObject,UITextViewDelegate,UITextPasteDelegate {
        var owner:NoteSelectionSurface
        var surface:VideoNoteSelection
        var proposed:VideoNoteSelection.Edit?
        private var paste:(source:[VideoNoteBlock],edit:VideoNoteSelection.Edit)?
        var rendering = false
        var blocks:[VideoNoteBlock]?
        var size:DynamicTypeSize?
        init(_ owner:NoteSelectionSurface) {
            self.owner = owner
            surface = owner.shown
        }
        // UIKit resolves pasteboard providers and performs the user's
        // native paste. A paste may arrive asynchronously. Never apply its
        // runs to a later document, selection or unrelated IME change.
        func textPasteConfigurationSupporting(_ target:any UITextPasteConfigurationSupporting,
                combineItemAttributedStrings items:[NSAttributedString],for textRange:UITextRange) -> NSAttributedString {
            paste = nil
            guard let view = target as? UITextView,view === owner.keyboard.view,owner.active(),
                  view.markedTextRange == nil,!rendering else { return NSAttributedString(string:"\u{fffc}") }
            let first = view.offset(from:view.beginningOfDocument,to:textRange.start)
            let last = view.offset(from:view.beginningOfDocument,to:textRange.end)
            guard first >= 0,last >= first,last <= surface.string.utf16.count else {
                return NSAttributedString(string:"\u{fffc}")
            }
            let range = NSRange(location:first,length:last-first)
            var pieces:[VideoNoteClipboard.Piece] = []
            for item in items where item.length > 0 {
                if let prior = pieces.last,!prior.text.hasSuffix("\n"),!item.string.hasPrefix("\n") {
                    pieces.append(.init(text:"\n"))
                }
                pieces.append(contentsOf:NoteSelectionSurface.pieces(item))
            }
            guard let edit = VideoNoteClipboard.paste(pieces,at:range) else {
                // The model refuses the object replacement character. Do
                // not turn an unsupported attachment paste into a deletion.
                return NSAttributedString(string:"\u{fffc}")
            }
            paste = (surface.source,edit)
            // Only model-owned attributes are redrawn after the native
            // transaction. No pasted attachment, script or hidden link is
            // retained in the view, draft, cloud document or undo stack.
            return NSAttributedString(string:edit.text)
        }
        func textView(_ textView:UITextView,shouldChangeTextIn range:NSRange,replacementText text:String) -> Bool {
            guard !rendering,owner.active() else { return false }
            if let paste,paste.source == surface.source,paste.edit.range == range,
               paste.edit.text.utf8.elementsEqual(text.utf8) {
                proposed = paste.edit
            } else { proposed = .init(range:range,text:text) }
            paste = nil
            return true
        }
        private func pending(_ view:UITextView) -> Bool {
            let marked = view.markedTextRange != nil
            if owner.composing != marked { owner.composing = marked }
            return marked
        }
        func textViewDidChange(_ textView:UITextView) {
            guard !rendering,!pending(textView) else { return }
            defer { proposed = nil; paste = nil }
            let candidate = paste.flatMap { $0.source == surface.source ? $0.edit : nil } ?? proposed
            guard let edit = VideoNoteSelection.Edit.committed(from:surface.string,to:textView.textStorage.string,
                                                                proposed:candidate) else {
                if candidate?.pasted != nil {
                    blocks = nil
                    present(textView,selection:owner.selection)
                }
                return
            }
            if let applied = owner.commit(edit,surface) {
                surface = applied.surface
                present(textView,selection:applied.cursor)
            } else {
                // A protected marker or stale account never gets written
                // back as user text, even during paste or autocorrection.
                blocks = nil
                present(textView,selection:owner.selection)
            }
        }
        func textViewDidChangeSelection(_ textView:UITextView) {
            guard !rendering,owner.active() else { return }
            let finishing = owner.composing
            guard !pending(textView) else { return }
            if !textView.textStorage.string.utf8.elementsEqual(surface.string.utf8) {
                if finishing { textViewDidChange(textView) }
                return
            }
            let next = textView.selectedRange
            guard next.location != NSNotFound,owner.selection != next else { return }
            owner.selection = next
        }
        func textViewDidEndEditing(_ textView:UITextView) {
            if !rendering { textViewDidChange(textView) }
        }
        func present(_ view:UITextView,selection:NSRange) {
            guard !rendering,view.markedTextRange == nil else { return }
            rendering = true
            defer { rendering = false }
            let storage = view.textStorage
            let same = storage.string.utf8.elementsEqual(surface.string.utf8)
            if !same || blocks != surface.source || size != owner.typeSize {
                let value = NoteSelectionSurface.rendered(surface)
                if same {
                    // Leave the system's typed string and cursor intact.
                    // Only restore model attributes after the IME commits.
                    storage.beginEditing()
                    value.enumerateAttributes(in:NSRange(location:0,length:value.length),options:[]) { fields,span,_ in
                        storage.setAttributes(fields,range:span)
                    }
                    storage.endEditing()
                } else {
                    storage.setAttributedString(value)
                }
                blocks = surface.source
                size = owner.typeSize
            }
            if selection.location >= 0,selection.location <= storage.length,
               selection.length >= 0,selection.length <= storage.length-selection.location,
               view.selectedRange != selection {
                view.selectedRange = selection
                view.scrollRangeToVisible(selection)
            }
            if selection.length == 0,owner.selection == selection,let flags = owner.typing {
                let run = VideoNoteText.Run(text:" ",formats:flags)
                let sample = VideoNoteSelection(.init(title:"",blocks:[.text(run.row(" ",bullet:true))]))
                view.typingAttributes = NoteSelectionSurface.rendered(sample).attributes(at:0,effectiveRange:nil)
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> UITextView {
        let view = BodyView()
        view.restore = { [weak state = context.coordinator] redo in
            guard let state,!state.rendering,state.owner.active(),!state.owner.composing else { return }
            state.owner.restore(redo)
        }
        view.isEditable = true
        view.isSelectable = true
        // Use UIKit's own copy, cut and paste menu. Do not fetch the system
        // pasteboard in advance or import arbitrary attachment attributes.
        view.allowsEditingTextAttributes = true
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.font = .preferredFont(forTextStyle:.body)
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.backgroundColor = .clear
        view.delegate = context.coordinator
        view.pasteDelegate = context.coordinator
        view.textContainerInset = .init(top:12,left:12,bottom:16,right:12)
        view.adjustsFontForContentSizeCategory = true
        keyboard.view = view
        return view
    }
    func updateUIView(_ view:UITextView,context:Context) {
        let state = context.coordinator
        state.owner = self
        guard view.markedTextRange == nil,!composing else { return }
        state.surface = shown
        state.present(view,selection:selection)
    }
    static func dismantleUIView(_ view:UITextView,coordinator:Coordinator) {
        if coordinator.owner.keyboard.view === view { coordinator.owner.keyboard.view = nil }
        (view as? BodyView)?.restore = nil
        view.pasteDelegate = nil
        view.delegate = nil
    }
    private static func pieces(_ value:NSAttributedString) -> [VideoNoteClipboard.Piece] {
        var result:[VideoNoteClipboard.Piece] = []
        let text = value.string as NSString
        var index = 0
        while index < value.length {
            var effective = NSRange(location:0,length:0)
            let fields = value.attributes(at:index,effectiveRange:&effective)
            // Attribute runs can end inside an emoji, ZWJ sequence or a
            // combining accent. Consume the complete grapheme just once.
            let last = min(value.length,max(index+1,NSMaxRange(effective)))
            let end = NSMaxRange(text.rangeOfComposedCharacterSequence(at:last-1))
            let part = text.substring(with:NSRange(location:index,length:end-index))
            var flags = Set<VideoNoteStyles.Format>()
            if let font = fields[.font] as? UIFont {
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.traitBold) { flags.insert(.bold) }
                if traits.contains(.traitItalic) { flags.insert(.italic) }
            }
            if let underline = fields[.underlineStyle] as? NSNumber,underline.intValue != 0 { flags.insert(.underline) }
            if let strike = fields[.strikethroughStyle] as? NSNumber,strike.intValue != 0 { flags.insert(.strike) }
            if let background = fields[.backgroundColor] as? UIColor,background.cgColor.alpha > 0.01 {
                flags.insert(.highlight)
            }
            if let paragraph = fields[.paragraphStyle] as? NSParagraphStyle {
                let bullet = paragraph.textLists.contains { list in
                    let symbol = String(describing:list.markerFormat).lowercased()
                    return symbol.contains("disc") || symbol.contains("circle") || symbol.contains("square")
                }
                if bullet || (paragraph.firstLineHeadIndent == 18 && paragraph.headIndent == 18) {
                    flags.insert(.list)
                }
            }
            let url = (fields[.link] as? URL)?.absoluteString ?? (fields[.link] as? String)
            result.append(.init(text:part,styles:flags,address:url))
            index = end
        }
        return result
    }
    private static func rendered(_ shown:VideoNoteSelection) -> NSAttributedString {
        let base = UIFont.preferredFont(forTextStyle:.body)
        let result = NSMutableAttributedString(string:shown.string,attributes:[
            .font:base,.foregroundColor:UIColor.label
        ])
        for piece in shown.parts {
            guard case .text(let row) = shown.source[piece.index] else {
                result.addAttribute(.foregroundColor,value:UIColor.secondaryLabel,range:piece.range)
                continue
            }
            var start = piece.range.location
            for part in row.segments {
                let flags = part.formats
                let span = NSRange(location:start,length:part.text.utf16.count)
                start += span.length
                var traits = UIFontDescriptor.SymbolicTraits()
                if flags.contains(.bold) { traits.insert(.traitBold) }
                if flags.contains(.italic) { traits.insert(.traitItalic) }
                if let face = base.fontDescriptor.withSymbolicTraits(traits) {
                    result.addAttribute(.font,value:UIFont(descriptor:face,size:base.pointSize),range:span)
                }
                if flags.contains(.underline) {
                    result.addAttribute(.underlineStyle,value:NSUnderlineStyle.single.rawValue,range:span)
                }
                if flags.contains(.strike) {
                    result.addAttribute(.strikethroughStyle,value:NSUnderlineStyle.single.rawValue,range:span)
                }
                if flags.contains(.highlight) {
                    result.addAttributes([.backgroundColor:UIColor(red:1,green:243.0/255,blue:89.0/255,alpha:1),
                                          .foregroundColor:UIColor.black],range:span)
                }
                if flags.contains(.list) {
                    let style = NSMutableParagraphStyle()
                    style.firstLineHeadIndent = 18
                    style.headIndent = 18
                    result.addAttribute(.paragraphStyle,value:style,range:span)
                }
            }
        }
        return result
    }
}

private struct PublicNoteListRow:View {
    let note:PublicVideoNote
    let open:() -> Void
    let author:(Media) -> Void

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let person = note.author?.profile {
                Button { author(person) } label: { byline }
                    .buttonStyle(.borderless)
                    .accessibilityHint("查看作者空间")
                    .accessibilityIdentifier("note-public-author-\(note.id)")
            } else { byline }
            Button(action:open) {
                VStack(alignment:.leading,spacing:6) {
                    if !note.title.trimmed.isEmpty {
                        Text(verbatim:note.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    }
                    if !note.summary.trimmed.isEmpty {
                        Text(verbatim:note.summary).font(.callout).lineLimit(4)
                    }
                    HStack {
                        Text("查看全文").foregroundStyle(Color.accentColor)
                        Spacer()
                        Label(String(max(0,note.likes)),systemImage:note.hasLike ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .foregroundStyle(.secondary).accessibilityLabel("\(max(0,note.likes)) 赞")
                    }.font(.caption)
                }
                .foregroundStyle(.primary).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("note-public-open-\(note.id)")
        }
    }
    private var byline:some View {
        HStack(spacing:8) {
            Cover(note.author?.face ?? "",symbol:"person.fill")
                .frame(width:34,height:34).clipShape(Circle())
            VStack(alignment:.leading,spacing:3) {
                HStack {
                    Text(verbatim:(note.author?.name ?? "").trimmed.or("哔哩哔哩用户")).lineLimit(1)
                    if let badge = note.author?.badge {
                        Text(verbatim:badge).font(.caption2.weight(.semibold))
                            .padding(.horizontal,4).background(.quaternary,in:Capsule())
                    }
                }
                if !note.pubtime.isEmpty { Text(verbatim:note.pubtime).font(.caption2) }
            }
        }.font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
    }
}

struct PublicNoteDetail: View {
    let note: PublicVideoNote
    let viewer:VideoNotePublic.Viewer
    let select:(VideoNotePublic.Marker) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var document: VideoNoteDocument?
    @State private var rich:VideoNoteMediaPolicy.ReadOnly?
    @State private var originalLinks:[VideoNoteMediaPolicy.Reference] = []
    @State private var markers:[VideoNotePublic.Marker] = []
    @State private var issue: String?
    @State private var retry = 0
    private var current:Bool {
        !privateMode && !library.privacy.locked && !library.showLogin &&
            viewer.scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private var canSelectMedia:Bool {
        guard current,phase == .active,let engine = library.activeVideo,let source = engine.source else { return false }
        return viewer.accepts(engine.videoNoteSession(for:source))
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim:(document?.title ?? "").trimmed.or(note.title.trimmed).or("公开笔记")).font(.headline)
                    if !note.summary.isEmpty { Text(note.summary).font(.footnote).foregroundStyle(.secondary) }
                    if let author = note.author, !author.name.isEmpty { Text(author.name).font(.caption) }
                    if let url = note.article { Link("在网页查看", destination: url) }
                }
                if let rich,current,phase == .active {
                    Section {
                        NoteMediaReading(preview:rich,interactive:canSelectMedia,title:markerTitle) { anchor in
                            guard canSelectMedia,let marker = self.rich?.publicMarker(anchor,note:note,viewer:viewer) else { return }
                            select(marker)
                        }.id(rich.id)
                    } header: { Text("公开笔记 · 只读") }
                } else if let document,current {
                    if !markers.isEmpty {
                        Section("跳到视频时间点") {
                            ForEach(markers,id:\.index) { marker in
                                Button {
                                    guard current,phase == .active,markers.contains(marker) else { return }
                                    select(marker)
                                } label: {
                                    Label(markerTitle(marker.stamp),systemImage:"play.circle")
                                }.accessibilityIdentifier("note-public-jump-\(marker.index)")
                            }
                        }
                    }
                    ForEach(document.lines()) { line in
                        Text(rendered(line,in:document)).textSelection(.enabled)
                    }
                    if !originalLinks.isEmpty {
                        Section("原文链接") { NoteReferences(items:originalLinks) }
                    }
                } else if let issue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                    Button("重新读取") { retry += 1 }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("公开笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { close() } }
            .task(id:retry) { await load() }
        }
    }
    private func markerTitle(_ stamp:VideoNoteStamp) -> String {
        let time = VideoNote.stamp(stamp.seconds)
        let caption = stamp.label.trimmed
        var title = caption.isEmpty || caption == time ? time : caption + " · " + time
        if let engine = library.activeVideo,let source = engine.source,viewer.accepts(engine.videoNoteSession(for:source)),
           let i = engine.parts.firstIndex(where:{ $0.id == stamp.cid }),engine.parts.count > 1 {
            title = "P\(engine.parts[i].number > 0 ? engine.parts[i].number : i+1) · " + title
        } else if stamp.cidCount > 1,stamp.index >= 0,stamp.index < stamp.cidCount {
            title = "P\(stamp.index+1) · " + title
        }
        return title
    }
    private func rendered(_ line:VideoNoteDocument.Line,in document:VideoNoteDocument) -> AttributedString {
        var text = AttributedString()
        var span = AttributedString()
        func flush() {
            guard !span.characters.isEmpty else { return }
            text.append(noteWebLinks(span,trimEnd:false))
            span = AttributedString()
        }
        for index in line.indices {
            switch document.blocks[index] {
            case .text(let row):
                NoteSelectionEditor.append(row,to:&span,lineStart:index == line.id)
            case .quote(let row):
                flush()
                var quote = noteWebLinks(AttributedString("“" + row.text + "”"))
                quote.font = Font.body.italic()
                text.append(quote)
            case .stamp(let row):
                flush()
                let prefix = row.cidCount > 1 && row.index >= 0 && row.index < row.cidCount ? "P\(row.index+1) " : ""
                var marker = AttributedString("[" + prefix + row.label + "]")
                marker.foregroundColor = Color.accentColor
                text.append(marker)
            }
        }
        flush()
        if text.characters.last?.isNewline == true { text.characters.removeLast() }
        return text
    }
    private func load() async {
        guard current,note.cvid > 0,viewer.aid > 0,document == nil else { return }
        issue = nil
        do {
            let data = try await Service.shared.publicVideoNote(cvid: note.cvid)
            guard !Task.isCancelled,current else { return }
            let content = try VideoNotePublic.article(data,note:note,viewer:viewer)
            markers = content.markers
            document = content.document
            originalLinks = VideoNoteMediaPolicy.references(data.payload["content"].text)
        } catch let preview as VideoNoteMediaPolicy.ReadOnly {
            guard !Task.isCancelled,current else { return }
            rich = preview
        } catch {
            guard !Task.isCancelled,current else { return }
            issue = error.localizedDescription
        }
    }
}

private func noteWebLinks(_ input:AttributedString,trimEnd:Bool = true) -> AttributedString {
    var value = input
    if trimEnd,value.characters.last?.isNewline == true { value.characters.removeLast() }
    let raw = String(value.characters)
    for hit in VideoNoteClipboard.websites(raw) {
        guard let range = Range(hit.range,in:raw) else { continue }
        let start = value.characters.index(value.startIndex,offsetBy:raw.distance(from:raw.startIndex,to:range.lowerBound))
        let end = value.characters.index(start,offsetBy:raw[range].count)
        guard value[start..<end].runs.allSatisfy({ $0.link == nil }) else { continue }
        value[start..<end].link = hit.url
    }
    return value
}

private struct NoteReferences:View {
    let items:[VideoNoteMediaPolicy.Reference]
    var body:some View {
        ForEach(items) { entry in
            Link(destination:entry.destination) {
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:entry.label.trimmed.or("原文链接")).lineLimit(2)
                    Text(verbatim:entry.destination.absoluteString).font(.caption).textSelection(.enabled)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("note-reference-\(entry.id)")
        }
    }
}

private struct NoteMediaReading:View {
    let preview:VideoNoteMediaPolicy.ReadOnly
    let interactive:Bool
    let title:(VideoNoteStamp) -> String
    let select:(VideoNoteMediaPolicy.Anchor) -> Void
    @State private var opened:Int?
    var body:some View {
        if !preview.title.trimmed.isEmpty { Text(verbatim:preview.title).font(.headline) }
        ForEach(preview.rows.indices,id:\.self) { index in
            switch preview.rows[index] {
            case .text(let text,let quote):
                let body = noteWebLinks(NoteSelectionEditor.preview(text))
                if quote {
                    Text(body).padding(.leading,10).foregroundStyle(.secondary)
                        .overlay(alignment:.leading) { Capsule().fill(.secondary.opacity(0.45)).frame(width:3) }
                        .textSelection(.enabled)
                } else { Text(body).textSelection(.enabled) }
            case .stamp(let stamp):
                if interactive,let anchor = preview.anchor(at:index) {
                    Button { select(anchor) } label: {
                        Label(title(stamp),systemImage:"play.circle").font(.callout.monospacedDigit())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("跳到视频时间点，切换分 P 前会先确认")
                    .accessibilityIdentifier("note-media-jump-\(anchor.operation)")
                } else {
                    let prefix = stamp.cidCount > 1 && stamp.index >= 0 && stamp.index < stamp.cidCount
                        ? "P\(stamp.index+1) " : ""
                    Text(verbatim:"[" + prefix + stamp.label + "]").font(.callout.monospacedDigit())
                }
            case .image(let address):
                if let address {
                    Button(opened == index ? "收起图片" : "查看图片",systemImage:"photo") {
                        opened = opened == index ? nil : index
                    }.buttonStyle(.borderless).accessibilityIdentifier("note-image-\(index)")
                    if opened == index {
                        AsyncImage(url:address) { phase in
                            if let image = phase.image { image.resizable().scaledToFit().frame(maxHeight:480) }
                            else if phase.error != nil { Text("图片暂时无法显示，请在官方网页查看。").font(.footnote) }
                            else { ProgressView("正在加载图片") }
                        }.id(address)
                    }
                } else {
                    Label("请在官方网页查看此图片",systemImage:"photo").foregroundStyle(.secondary)
                }
            }
        }
        if !preview.references.isEmpty { NoteReferences(items:preview.references) }
    }
}
