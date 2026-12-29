// GPL-3.0 · BpxManagedAiBlock, BpxManagedAiPolicy and BpxPolicy (703).
import SwiftUI

struct BpxSummaryRequest:Identifiable {
    let id = UUID()
    let window:BpxSummaryWindow
    let video:VideoSummaryPolicy.Visit
    let session:VideoNotePlayback.Session
    let block:Int
    let captions:UUID
}

// No reference to the extension runtime or its callback input is passed to
// the model. The only way to start a billable operation is a new button tap.
struct BpxManagedSummary:View {
    let request:BpxSummaryRequest
    let visit:BpxPanelVisit
    let engine:Transport
    let owner:@MainActor () -> Bool
    let seek:@MainActor (Double) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage(CompanionChatPolicy.enabledKey) private var modelEnabled = false
    @AppStorage(BpxSummaryWindow.enabledKey) private var enabled = false
    @AppStorage("privateMode") private var privateMode = false
    @State private var trackID:String?
    @State private var destination:CompanionModel.Destination?
    @State private var loaded:Selection?
    @State private var input:BpxSummaryWindow.Input?
    @State private var attempt = UUID()
    @State private var sending:UUID?
    @State private var worker:Task<Void,Never>?
    @State private var answer = ""
    @State private var issue:String?
    @State private var auditID:UUID?
    private struct Diagnostics:Identifiable { let id:UUID }
    @State private var diagnostics:Diagnostics?
    @State private var settings = false
    @State private var closed = false
    private struct Selection:Equatable {
        let track:CaptionTrack
        let model:UUID
        let attempt:UUID
    }
    private var valid:Bool {
        !closed && !privateMode && owner() && !library.privacy.locked && !library.showLogin &&
            library.activeVideo === engine && visit.script.managedSummary && visit.menu == nil &&
            visit.scope == request.video.scope && visit.scope == library.historyScope &&
            revision == visit.revision && visit.authorized &&
            engine.videoNoteSession(for:request.video.item) == request.session &&
            engine.subtitles.identity == request.captions && !engine.storySwitching && !engine.inPictureInPicture
    }
    private var allowed:Bool { modelEnabled && enabled && valid && phase == .active && !settings }
    private var installation:UUID? {
        guard visit.authorized,let rows = try? BpxLocalTrackStore.installed() else { return nil }
        return rows.first {
            $0.enabled && $0.id == visit.script.id && $0.script.digest == visit.script.digest
        }?.installation
    }
    private var audit:BpxSummaryLog.Entry? {
        guard let auditID,let installation else { return nil }
        return BpxSummarySession.shared.log.rows(installation,scope:request.video.scope)
            .first { $0.id == auditID }
    }
    private var tracks:[CaptionTrack] {
        engine.subtitles.tracks.filter { track in
            guard track.file == nil,let url = track.url else { return false }
            return CaptionTrack.trusted(url)
        }
    }
    private var selection:Selection? {
        guard allowed,let destination else { return nil }
        let candidates = tracks
        guard let track = candidates.first(where:{ $0.id == trackID }) ??
                candidates.first(where:{ $0 == engine.subtitles.primary }) ?? candidates.first else { return nil }
        return Selection(track:track,model:destination.revision,attempt:attempt)
    }
    private func finish(_ id:UUID,_ result:BpxSummaryLog.Outcome,output:Int = 0) {
        guard sending == id else { return }
        BpxSummarySession.shared.log.finish(id,scope:library.historyScope,result:result,output:output)
        sending = nil
        worker = nil
    }
    private func cancel() {
        let pending = worker
        if let sending { finish(sending,.cancelled) }
        pending?.cancel()
        answer = ""
    }
    private func reset() {
        cancel()
        auditID = nil
        issue = nil
        loaded = nil
        input = nil
    }
    private func close() {
        closed = true
        reset()
        destination = nil
        dismiss()
    }
    private func modelChanged() {
        reset()
        attempt = UUID()
        destination = valid && modelEnabled && enabled ? CompanionModel.active(scope:request.video.scope) : nil
    }
    private func read(_ target:Selection?) async {
        guard !Task.isCancelled,target == selection else { return }
        reset()
        guard let target else { return }
        do {
            var lines = engine.subtitles.rows(target.track)
            if lines.isEmpty { lines = try await Service.shared.captionLines(target.track) }
            guard !Task.isCancelled,selection == target else { return }
            let window = request.window,title = request.video.item.title
            let captured = lines
            let result = await Task.detached(priority:.userInitiated) {
                window.input(title:title,lines:captured)
            }.value
            guard !Task.isCancelled,selection == target else { return }
            loaded = target
            input = result
            if result == nil { issue = "此区间没有可用字幕，可选择其他平台字幕。" }
        } catch {
            guard !Task.isCancelled,selection == target else { return }
            loaded = target
            issue = "未能读取这条平台字幕。"
        }
    }
    private func accepts(_ id:UUID,_ target:Selection) -> Bool {
        sending == id && target == loaded && target == selection && !Task.isCancelled &&
            BpxSummarySession.shared.log.running(id,scope:library.historyScope)
    }
    private func send(_ target:Selection) {
        guard target == selection,target == loaded,sending == nil,diagnostics == nil,
              let input,let destination,let installation else { return }
        let scope = request.video.scope
        guard CompanionModel.active(scope:scope) == destination else { modelChanged(); return }
        let id = BpxSummarySession.shared.log.start(installation,scope:scope,input:input.size)
        sending = id
        auditID = id
        answer = ""
        issue = nil
        let messages = [CompanionModelMessage(role:"system",content:input.system),
                        CompanionModelMessage(role:"user",content:input.user)]
        worker = Task { @MainActor in
            defer { if sending == id { finish(id,.cancelled) } }
            guard accepts(id,target) else { return }
            do {
                let result = try await CompanionModel.answer(scope:scope,messages:messages,expected:target.model,
                    answerBudget:BpxSummaryWindow.outputLimit,authorized:{ accepts(id,target) }) { text in
                        if accepts(id,target) { answer = text }
                    }
                guard accepts(id,target) else { return }
                answer = result
                finish(id,.success,output:result.utf16.count)
            } catch {
                guard accepts(id,target) else { return }
                answer = ""
                finish(id,error is CancellationError ? .cancelled : .failed(.classify(error)))
                issue = (error as? Failure)?.message ?? "本次摘要已中止，未自动重试。"
            }
        }
    }
    @ViewBuilder private var access:some View {
        Section {
            Text(verbatim:visit.script.title).font(.headline)
            Text(verbatim:"申请总结 " + request.window.label).monospacedDigit()
            Toggle("BiliPai AI",isOn:$modelEnabled)
            Toggle("允许 BPX 提出字幕摘要请求",isOn:$enabled).disabled(!modelEnabled)
            Button("本次会话的摘要记录",systemImage:"clock.arrow.circlepath") {
                guard sending == nil,valid,phase == .active,let installation else { return }
                diagnostics = Diagnostics(id:installation)
            }.disabled(sending != nil)
            if modelEnabled,enabled {
                Button { settings = true } label: {
                    Label(destination == nil ? "设置伴读模型" : "更改伴读模型",systemImage:"slider.horizontal.3")
                }.disabled(sending != nil)
                if let destination {
                    Text(verbatim:destination.model + " · " + destination.host).font(.callout.monospaced())
                }
            }
            if visit.script.panel?.subtitles == true,!visit.script.imageDomains.isEmpty {
                Label("此扩展也单独声明了读取字幕和网络图片权限。",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.footnote)
            }
        } header: {
            Text("由 BiliPai 处理")
        } footer: {
            Text("开关只允许提出请求。每次向模型服务发送前都需要你确认，可能产生费用。关闭开关会取消未完成的生成，已经发送的内容无法撤回。")
        }
    }
    @ViewBuilder private func preview(_ captured:BpxSummaryWindow.Input,target:Selection) -> some View {
        Section {
            Text("共 \(captured.cues.count) 条字幕，含提示词共 \(captured.size) 个 UTF-16 单元。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("查看将发出的完整内容") {
                Text(verbatim:captured.system).font(.callout)
                Text(verbatim:captured.user).font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            if sending == nil {
                Button(answer.isEmpty ? "仅本次允许发送并总结" : "再次授权并重新生成") { send(target) }
                    .accessibilityIdentifier("bpx-summary-send")
            } else {
                ProgressView("正在生成摘要")
                Button("停止生成",role:.cancel) { cancel() }
            }
        } header: { Text("授权预览") } footer: {
            Text("只发固定指令、视频标题和此区间的字幕。每次最多取 80 条字幕。不会附加本机文件、聊天记录、评论或个人提示词。扩展收不到模型密钥和回答。")
        }
        if !answer.isEmpty {
            Section("模型生成的区间摘要") {
                Text(verbatim:answer).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                if sending == nil {
                    let references = captured.references(answer)
                    if references.isEmpty { Text("没有能对应到本次字幕的引用。").foregroundStyle(.secondary) }
                    ForEach(references) { cue in
                        Button {
                            guard target == selection,target == loaded,sending == nil,
                                  captured.references(answer).contains(cue),engine.surfaceSeekable else { return }
                            seek(cue.from)
                        } label: {
                            HStack {
                                Label(VideoNote.stamp(Int(cue.from)),systemImage:"play.circle").monospacedDigit()
                                Text(verbatim:cue.label).multilineTextAlignment(.leading)
                            }
                        }.disabled(!engine.surfaceSeekable || engine.controlsLocked || cue.from >= engine.surfaceDuration)
                            .accessibilityHint(Text(verbatim:cue.text))
                    }
                }
            }
        }
        if let audit {
            Section("本次请求记录") {
                LabeledContent("状态",value:audit.result.status.rawValue)
                LabeledContent("扩展",value:visit.script.id)
                LabeledContent("用时",value:"\(audit.elapsedMS) ms")
                LabeledContent("输入 / 输出",value:"\(audit.input) / \(audit.output)")
            }.font(.footnote)
        }
    }
    @ViewBuilder private var subtitleSection:some View {
        if tracks.isEmpty {
            Text("当前没有可用的平台字幕。导入字幕和扩展字幕不会用于托管摘要。")
        } else if let target = selection {
            Section("字幕来源") {
                Picker("平台字幕",selection:Binding(get:{ target.track.id },set:{ next in
                    guard sending == nil,tracks.contains(where:{ $0.id == next }) else { return }
                    reset()
                    trackID = next
                })) {
                    ForEach(tracks) { row in Text(verbatim:row.label).tag(row.id) }
                }.disabled(sending != nil)
                if loaded != target { ProgressView("读取区间字幕") }
                if let issue {
                    Text(issue).foregroundStyle(.secondary)
                    if loaded == target,input == nil { Button("重新读取字幕") { attempt = UUID() } }
                }
            }
            if loaded == target,let input { preview(input,target:target) }
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if valid {
                    access
                    if allowed,destination != nil { subtitleSection }
                }
            }
            .navigationTitle("字幕区间摘要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button("完成") { close() } }
            }
        }
        .privacySensitive()
        .sheet(isPresented:$settings,onDismiss:modelChanged) {
            NavigationStack { CompanionModelSettings(scope:request.video.scope) }
        }
        .sheet(item:$diagnostics) { review in
            NavigationStack {
                BpxSummaryHistory(installation:review.id,scope:request.video.scope)
                    .toolbar {
                        ToolbarItem(placement:.confirmationAction) {
                            Button("完成") { diagnostics = nil }
                        }
                    }
            }
        }
        .task(id:selection) { [selection] in await read(selection) }
        .onChange(of:valid,initial:true) { if !valid { close() } }
        .onChange(of:modelEnabled && enabled,initial:true) { modelChanged() }
        .onChange(of:phase) {
            if phase != .active { reset() }
            else { modelChanged() }
        }
        .onReceive(NotificationCenter.default.publisher(for:CompanionModel.changed)) { notification in
            if notification.object as? Int == request.video.scope.primary { modelChanged() }
        }
        .onDisappear { reset() }
    }
}

// BpxRuntimeLogStore is in memory only. Nothing is exposed to BPX callbacks.
@MainActor @Observable final class BpxSummarySession {
    static let shared = BpxSummarySession()
    var log = BpxSummaryLog()
}

// BpxDiagnosticsSheet, limited to the host-managed summary task.
struct BpxSummaryHistory:View {
    @State private var installation:UUID
    @State private var scope:HistoryScope
    // A pending clear confirmation cannot move to a replacement installation
    // or to another account when SwiftUI updates the parent settings list.
    init(installation:UUID,scope:HistoryScope) {
        _installation = State(initialValue:installation)
        _scope = State(initialValue:scope)
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @State private var traces = true
    @State private var filter:BpxSummaryLog.Status?
    @State private var clearing = false
    private var current:Bool {
        guard !privateMode,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              revision == BpxLocalTrackStore.revision,
              let rows = try? BpxLocalTrackStore.installed() else { return false }
        return rows.contains { $0.installation == installation && $0.script.managedSummary }
    }
    private func row(_ entry:BpxSummaryLog.Entry) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(entry.finished,format:.dateTime.hour().minute().second()).monospacedDigit()
                Text(entry.result.status.rawValue).fontWeight(.medium)
                Spacer()
                Text(verbatim:"\(entry.elapsedMS) ms").monospacedDigit()
            }
            if case let .failed(category) = entry.result {
                Text(category.rawValue).foregroundStyle(.secondary)
            }
            if traces {
                Text("播放页 · 字幕区间摘要 · 已脱敏").foregroundStyle(.secondary)
            } else {
                Text("输入 \(entry.input) · 输出 \(entry.output)").monospacedDigit()
            }
        }.font(.callout).accessibilityElement(children:.combine)
    }
    var body:some View {
        List {
            if current {
                let log = BpxSummarySession.shared.log
                let all = log.rows(installation,scope:scope)
                let entries = log.rows(installation,scope:scope,traces:traces,status:filter)
                Section {
                    Picker("记录类型",selection:$traces) {
                        Text("执行记录（\(min(30,all.count))）").tag(true)
                        Text("用量（\(all.count)）").tag(false)
                    }.pickerStyle(.segmented)
                    if !traces {
                        Picker("状态",selection:$filter) {
                            Text("全部").tag(nil as BpxSummaryLog.Status?)
                            ForEach(BpxSummaryLog.Status.allCases,id:\.self) { value in
                                Text(value.rawValue).tag(Optional(value))
                            }
                        }
                    }
                } footer: {
                    Text("此扩展仅在内存中保留最近 30 条执行记录和 80 条用量记录。切换账号、进入无痕模式或锁定应用时清空。")
                }
                Section {
                    if entries.isEmpty {
                        Text(all.isEmpty ? "本次会话暂无摘要记录。" : "没有匹配的记录。").foregroundStyle(.secondary)
                    } else {
                        ForEach(entries) { entry in row(entry) }
                    }
                } footer: {
                    if !traces {
                        Text("按 UTF-16 单元统计预览输入和完成的输出。取消或失败时输出记为 0，服务商仍可能收费。实际用量和费用以服务商账单为准。")
                    }
                }
                if !all.isEmpty {
                    Button("清空此扩展的摘要记录",role:.destructive) { clearing = true }
                        .confirmationDialog("清空此扩展的执行和用量记录？",isPresented:$clearing) {
                            Button("清空",role:.destructive) {
                                guard current else { return }
                                BpxSummarySession.shared.log.clear(installation,scope:scope)
                            }
                        }
                }
            }
        }
        .privacySensitive()
        .navigationTitle("字幕摘要记录")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:current,initial:true) { if !current { dismiss() } }
    }
}
