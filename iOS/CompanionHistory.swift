// GPL-3.0 · VideoFreeAiChatSheet.VideoFreeChatHistoryStrip
import SwiftUI
import Darwin

// Serialize changes across windows. Prepare the protected file off the UI
// thread, then recheck the original visit at the point of publication.
private actor CompanionHistoryDisk {
    typealias P = CompanionHistoryPolicy
    static let shared = CompanionHistoryDisk()
    private var writing = Set<Int>()
    private let directory = LibraryFiles.folder.appendingPathComponent("CompanionHistory",isDirectory:true)
    private let maxBytes = 32 * 1024 * 1024
    private func location(_ primary:Int) -> URL {
        directory.appendingPathComponent("primary-\(primary).plist")
    }
    private func staging(_ primary:Int) -> URL {
        directory.appendingPathComponent(".pending-\(primary)")
    }
    private func checkDirectory() throws {
        let attributes = try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard attributes.isDirectory == true,attributes.isSymbolicLink != true else {
            throw Failure("历史对话目录不可用。")
        }
    }
    private func read(_ scope:P.Scope) throws -> P.Archive {
        try Task.checkCancellation()
        guard scope.valid else { throw CancellationError() }
        let file = location(scope.primary)
        let failure = Failure("无法读取本机历史，请解锁后重试。已有对话未被覆盖。")
        let size:Int
        do {
            try checkDirectory()
            // A previous launch could have ended between staging and rename.
            // Never recover a draft that did not pass the final ownership check.
            if !writing.contains(scope.primary) {
                let old = staging(scope.primary)
                if let info = try? old.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                   info.isRegularFile == true,info.isSymbolicLink != true {
                    try? FileManager.default.removeItem(at:old)
                }
            }
            let attributes = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attributes.isRegularFile == true,attributes.isSymbolicLink != true,
                  let bytes = attributes.fileSize,(1...maxBytes).contains(bytes) else { throw failure }
            size = bytes
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return P.Archive(primary:scope.primary)
        } catch { throw failure }
        guard let data = try? Data(contentsOf:file),data.count == size,
              let archive = try? PropertyListDecoder().decode(P.Archive.self,from:data),
              archive.valid(for:scope.primary) else { throw failure }
        return archive
    }
    func list(_ scope:P.Scope) throws -> [P.Session] {
        try read(scope).visible(in:scope)
    }
    func update(_ change:P.Change,scope:P.Scope,
                allowed:@escaping @MainActor @Sendable () -> Bool) async throws -> [P.Session] {
        guard writing.insert(scope.primary).inserted else { throw Failure("其他窗口正在更新对话，请稍后重试。") }
        defer { writing.remove(scope.primary) }
        var archive = try read(scope)
        guard archive.apply(change,in:scope) else { throw Failure("对话已变化，请重新打开历史记录。") }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(archive)
        guard data.count <= maxBytes else { throw Failure("本机历史空间已满，请删除旧记录后再保存。") }
        try Task.checkCancellation()
        guard await allowed() else { throw CancellationError() }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try checkDirectory()
        var folder = directory
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let file = location(scope.primary)
        let pending = staging(scope.primary)
        try data.write(to:pending,options:[.atomic,.completeFileProtection])
        do {
            try await MainActor.run {
                try Task.checkCancellation()
                guard allowed() else { throw CancellationError() }
                let result = pending.withUnsafeFileSystemRepresentation { from in
                    file.withUnsafeFileSystemRepresentation { to -> Int32 in
                        guard let from,let to else { return -1 }
                        return Darwin.rename(from,to)
                    }
                }
                guard result == 0 else { throw Failure("无法更新本机历史，原记录未被替换。") }
            }
        } catch {
            try? FileManager.default.removeItem(at:pending)
            throw error
        }
        return archive.visible(in:scope)
    }
}

struct CompanionHistory:View {
    private typealias P = CompanionHistoryPolicy
    let visit:VideoSummaryPolicy.Visit
    let chat:VideoCompanionSession
    let authorized:() -> Bool
    let restore:(CompanionHistoryPolicy.Selection) -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var scope:P.Scope?
    @State private var rows:[P.Session] = []
    @State private var candidate:[P.Turn] = []
    @State private var deleting:P.Session?
    @State private var switching:P.Selection?
    @State private var error:String?
    @State private var notice:String?
    @State private var loaded = false
    @State private var work:Task<Void,Never>?
    @State private var ticket:UUID?

    private var current:P.Scope? {
        guard phase == .active,!privateMode,authorized(),!library.showLogin,!library.privacy.locked,
              visit.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              chat.visit?.id == visit.id,chat.currentTurn == nil,!chat.spoilerSafe,
              let model = chat.destination else { return nil }
        let value = P.Scope(primary:visit.scope.primary,bvid:visit.item.bv,cid:visit.item.cid,
                            conversation:model.conversation)
        return value.valid ? value : nil
    }
    private func allowed(_ expected:P.Scope,_ request:UUID) -> Bool {
        ticket == request && current == expected && scope == expected &&
            UserDefaults.standard.bool(forKey:CompanionChatPolicy.enabledKey) &&
            !UserDefaults.standard.bool(forKey:"privateMode") &&
            CompanionModel.active(scope:visit.scope)?.conversation == expected.conversation
    }
    private func select(_ record:P.Session) {
        guard let scope,current == scope,ticket == nil,rows.contains(record) else { return }
        let choice = P.Selection(record:record,replacing:chat.turns.map(\.id))
        if choice.requiresConfirmation { switching = choice }
        else { perform(resuming:choice) }
    }
    private func capture(start:Int = 0) -> [P.Turn] {
        let eligible = chat.turns.dropFirst(start).reversed().lazy.compactMap { turn in
            P.Turn.capture(question:turn.question,answer:turn.answer,position:turn.position,
                complete:turn.status == .complete,privateTurn:turn.privateTurn,
                spoilerSafe:turn.spoilerSafe || turn.protectedUntilMS != nil,hasImages:turn.imageCount != 0,
                hasSample:turn.insightSummary != nil || !turn.peaks.isEmpty)
        }
        return Array(eligible.prefix(P.turnLimit).reversed())
    }
    private func continuation(_ record:P.Session) -> [P.Turn]? {
        guard let active = chat.activeHistory,active.record == record,rows.contains(record),
              let start = active.nextIndex(in:chat.turns.map(\.id)) else { return nil }
        let extra = capture(start:start)
        guard !extra.isEmpty,Array((record.turns + extra).suffix(P.turnLimit)) == candidate else { return nil }
        return extra
    }
    private func reset() {
        work?.cancel()
        work = nil
        ticket = nil
        scope = nil
        rows = []
        candidate = []
        deleting = nil
        switching = nil
        loaded = false
        notice = nil
        error = nil
    }
    private func perform(_ change:P.Change? = nil,resuming selected:P.Selection? = nil) {
        guard ticket == nil,let expected = current,scope == expected else { return }
        let request = UUID()
        let live = chat.turns.map(\.id)
        ticket = request
        notice = nil
        error = nil
        work = Task { @MainActor in
            defer { if ticket == request { ticket = nil; work = nil } }
            guard allowed(expected,request) else { return }
            do {
                let records:[P.Session]
                if let change {
                    switch change {
                    case .save(let turns):
                        guard turns == capture() else { throw Failure("当前对话已变化，请重新打开历史记录。") }
                    case .append(let prior,let extra):
                        guard continuation(prior) == extra else { throw Failure("当前对话已变化，原记录未更新。") }
                    case .delete:break
                    }
                    records = try await CompanionHistoryDisk.shared.update(change,scope:expected) {
                        allowed(expected,request) && chat.turns.map(\.id) == live
                    }
                } else {
                    records = try await CompanionHistoryDisk.shared.list(expected)
                }
                guard !Task.isCancelled,allowed(expected,request) else { return }
                rows = records
                loaded = true
                if let selected {
                    guard records.contains(selected.record),selected.matches(expected,live:chat.turns.map(\.id)),
                          restore(selected) else {
                        throw Failure("当前对话或历史记录已变化，未恢复。")
                    }
                } else if let change {
                    switch change {
                    case .save,.append:
                        if live == chat.turns.map(\.id),let first = records.first,first.turns == candidate {
                            chat.trackHistory(first)
                        }
                        if case .append = change { notice = "原记录已更新。" }
                        else { notice = "已保存到本机。" }
                    case .delete(let previous):
                        if chat.activeHistory?.record == previous { chat.trackHistory(nil) }
                        notice = "已从本机删除。"
                    }
                }
            } catch is CancellationError {
                return
            } catch let failure {
                guard !Task.isCancelled,allowed(expected,request) else { return }
                error = (failure as? Failure)?.message ?? "本机历史操作失败，请解锁设备并检查剩余空间。"
            }
        }
    }

    @ViewBuilder private func detail(_ id:UUID) -> some View {
        if let scope,current == scope,let record = rows.first(where:{ $0.id == id }) {
            List {
                Section {
                    Button(chat.turns.isEmpty ? "恢复到新对话" : "切换到这段对话",systemImage:"arrow.counterclockwise") {
                        select(record)
                    }
                    .disabled(ticket != nil)
                    .accessibilityIdentifier("companion-history-restore")
                } footer: {
                    Text("保留输入框中未发送的问题。恢复后下次预览可能包含这些问答，仍需手动确认发送。")
                }
                ForEach(record.turns.indices,id:\.self) { index in
                    let turn = record.turns[index]
                    Section(VideoNote.stamp(turn.position)) {
                        Text(verbatim:turn.question).fontWeight(.semibold).textSelection(.enabled)
                        Text(verbatim:turn.answer).textSelection(.enabled)
                    }
                }
            }.navigationTitle("历史对话").navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("对话已不可用",systemImage:"clock")
        }
    }
    private var saving:some View {
        let active = chat.activeHistory?.record
        let disabled = !loaded || ticket != nil || candidate.isEmpty || rows.contains(where:{ $0.turns == candidate })
        return Section {
            if let active,loaded {
                if let extra = continuation(active) {
                    Button("更新原记录（新增 \(extra.count) 轮）",systemImage:"arrow.triangle.2.circlepath") {
                        perform(.append(active,extra))
                    }
                    .disabled(disabled)
                    .accessibilityIdentifier("companion-history-update")
                    if active.turns.count + extra.count > P.turnLimit {
                        Text("更新仅保留最近 \(P.turnLimit) 轮。如需保留原记录，请另存。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if !rows.contains(active) {
                    Text("原记录已变化或删除，当前对话可以另存。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button(active == nil ? "保存当前对话到本机（\(candidate.count) 轮）" : "另存为新记录（\(candidate.count) 轮）",
                   systemImage:"square.and.arrow.down") { perform(.save(candidate)) }
                .accessibilityIdentifier("companion-history-save")
                .disabled(disabled)
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if ticket != nil { ProgressView() }
        } header: {
            Text("仅手动保存")
        } footer: {
            Text("本账号保留最近 30 条，超过上限时移除最早的记录。每次保存最近 24 轮完整纯文字问答。无痕、防剧透、附图、带样本、含凭据或回答超过 12,000 字的轮次会跳过。")
        }
    }
    private var history:some View {
        List {
            saving
            Section("当前视频分 P 与模型") {
                if loaded && rows.isEmpty { Text("还没有保存对话。").foregroundStyle(.secondary) }
                if let latest = rows.first,chat.turns.isEmpty {
                    Button("继续上次对话",systemImage:"arrow.counterclockwise") { select(latest) }
                        .disabled(ticket != nil)
                        .accessibilityIdentifier("companion-history-latest")
                }
                ForEach(rows) { record in
                    NavigationLink(value:record.id) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(verbatim:record.title).lineLimit(2)
                            HStack {
                                if chat.activeHistory?.record == record { Text("当前").foregroundStyle(Color.accentColor) }
                                Text(record.saved,format:.dateTime.year().month().day().hour().minute())
                                Text("\(record.turns.count) 轮")
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(allowsFullSwipe:false) {
                        Button("删除",role:.destructive) { deleting = record }
                    }
                    .swipeActions(edge:.leading,allowsFullSwipe:false) {
                        Button("继续",systemImage:"bubble.left.and.bubble.right") { select(record) }
                    }
                    .contextMenu {
                        Button("继续这段对话",systemImage:"bubble.left.and.bubble.right") { select(record) }
                        Button("删除本机记录",role:.destructive) { deleting = record }
                    }
                    .disabled(ticket != nil)
                }
            }
        }
        .navigationDestination(for:UUID.self) { id in detail(id) }
        .navigationTitle("本机历史对话").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } }
            ToolbarItem(placement:.primaryAction) {
                Button("刷新历史",systemImage:"arrow.clockwise") { perform() }
                    .disabled(ticket != nil)
            }
        }
        .confirmationDialog("从本机删除这段对话？",isPresented:Binding(get:{ deleting != nil },set:{
            if !$0 { deleting = nil }
        }),titleVisibility:.visible,presenting:deleting) { record in
            Button("删除",role:.destructive) { perform(.delete(record)) }
        } message: { record in Text(verbatim:record.title) }
    }
    var body:some View {
        NavigationStack {
            if let scope,current == scope { history }
        }
        .privacySensitive()
        .confirmationDialog("切换到这段历史对话？",isPresented:Binding(get:{ switching != nil },set:{
            if !$0 { switching = nil }
        }),titleVisibility:.visible,presenting:switching) { choice in
            Button("切换对话",role:.destructive) { perform(resuming:choice) }
            Button("取消",role:.cancel) {}
        } message: { choice in
            Text(verbatim:"将打开「\(choice.record.title)」。当前未保存的问答会丢失，输入框中的问题会保留。")
        }
        .alert("本机历史",isPresented:Binding(get:{ error != nil },set:{ if !$0 { error = nil } })) {
            Button("知道了",role:.cancel) {}
        } message: { Text(error ?? "") }
        .onChange(of:current,initial:true) { _,value in
            reset()
            if let value {
                scope = value
                candidate = capture()
                perform()
            } else if phase == .active { dismiss() }
        }
        .onDisappear { reset() }
    }
}
