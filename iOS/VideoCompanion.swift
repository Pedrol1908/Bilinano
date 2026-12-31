// GPL-3.0 · AiVideoCompanionHost, VideoFreeAiChatController, VideoFreeAiChatSheet.
import SwiftUI
import PhotosUI
import AVFoundation

// Per Detail instance. Closing the sheet cancels generation; reopening the
// same part retains completed turns in memory. Local history is opt-in.
@MainActor @Observable final class VideoCompanionSession {
    typealias Policy = CompanionChatPolicy
    typealias Visit = VideoSummaryPolicy.Visit
    struct Preview:Identifiable {
        let id = UUID()
        let permission:Policy.Permission
        let destination:CompanionModel.Destination
        let question:String
        let draft:String
        let cutoffMS:Int?
        let insightSummary:String?
        let peaks:[CompanionInsightPolicy.Peak]
        let position:Int
        let skillName:String?
        let previous:UUID?
        let reference:Policy.Reference?
        let request:[CompanionModelMessage]
    }
    struct Turn:Identifiable {
        enum Status { case pending,complete,stopped,failed }
        let id = UUID()
        let question:String
        let position:Int
        var answer = ""
        var status:Status = .pending
        var appended = false
        var usedSkillName:String?
        var imageCount = 0
        var failure:String?
        var insightSummary:String?
        var peaks:[CompanionInsightPolicy.Peak] = []
        var spoilerSafe = false
        var protectedUntilMS:Int?
        var privateTurn = false
    }
    private(set) var visit:Visit?
    private(set) var turns:[Turn] = []
    private(set) var activeHistory:CompanionHistoryPolicy.Active?
    private(set) var destination:CompanionModel.Destination?
    var attachInfo = true
    var attachSubtitles = true
    var spoilerSafe = false
    private(set) var skillConfig:CompanionSkillPolicy?
    var pinnedSkillID:String?

    func useSkills(_ config:CompanionSkillPolicy?) {
        skillConfig = config
        pinnedSkillID = config?.pinned(pinnedSkillID)?.id
    }
    func reloadSkillsIfChanged() -> Bool {
        guard let visit else { return true }
        let updated = CompanionSkillStore.read(visit.scope)
        guard updated != skillConfig else { return false }
        useSkills(updated)
        return true
    }
    var question = ""
    var photos:[CompanionImage] = []
    var message:String?
    var position = 0
    private(set) var currentTurn:UUID?
    private(set) var activePermission:Policy.Permission?
    private(set) var activeCutoffMS:Int?
    private(set) var finishedInsight:UUID?
    @ObservationIgnored private var runner:Task<Void,Never>?

    func open(_ next:Visit,position:Int) {
        if let prior = visit,prior.item.key != next.item.key || prior.item.aid != next.item.aid ||
            prior.scope != next.scope || prior.seat != next.seat { forget() }
        if let previous = visit,previous.id != next.id { stop() }
        visit = next
        self.position = position
        useSkills(CompanionSkillStore.read(next.scope))
        refreshModel()
    }
    func refreshModel() {
        let next = visit.flatMap { CompanionModel.active(scope:$0.scope) }
        if next != destination {
            stop()
            if next?.conversation != destination?.conversation {
                photos.removeAll()
                if !turns.isEmpty {
                    reset()
                    message = "伴读模型已更改，已清空上个模型的对话。"
                }
            }
            destination = next
        }
    }
    func cycleEffort(_ expected:UUID) {
        guard let visit,currentTurn == nil,destination?.revision == expected else { return }
        do {
            try CompanionModel.cycleEffort(scope:visit.scope,expected:expected)
            refreshModel()
            guard let destination else { return }
            message = "思考强度已切换为" + destination.effort.label + "，下次提问时生效。"
        } catch {
            refreshModel()
            message = (error as? Failure)?.message ?? "切换思考强度失败。"
        }
    }
    func stop() {
        runner?.cancel()
        runner = nil
        if let id = currentTurn,let index = turns.firstIndex(where:{ $0.id == id }) {
            turns[index].answer = ""
            turns[index].status = .stopped
        }
        if let id = activePermission?.insight { finishedInsight = id }
        currentTurn = nil
        activePermission = nil
        activeCutoffMS = nil
    }
    func reset() {
        stop()
        turns.removeAll()
        activeHistory = nil
        photos.removeAll()
        question = ""
        message = nil
    }
    func trackHistory(_ record:CompanionHistoryPolicy.Session?) {
        guard let record,let last = turns.last else { activeHistory = nil; return }
        activeHistory = .init(record:record,through:last.id)
    }
    func restoreHistory(_ choice:CompanionHistoryPolicy.Selection,for source:Visit) -> Bool {
        guard source.id == visit?.id,let destination,CompanionModel.active(scope:source.scope) == destination,
              !UserDefaults.standard.bool(forKey:"privateMode"),!spoilerSafe,currentTurn == nil,
              photos.isEmpty,choice.matches(.init(primary:source.scope.primary,bvid:source.item.bv,
                  cid:source.item.cid,conversation:destination.conversation),live:turns.map(\.id)) else { return false }
        // Keep the unsent question. Regenerate live IDs so old previews,
        // note insertions and timestamp actions cannot target a new turn.
        turns = choice.record.turns.map { saved in
            var turn = Turn(question:saved.question,position:saved.position)
            turn.answer = saved.answer
            turn.status = .complete
            return turn
        }
        trackHistory(choice.record)
        message = (question.isEmpty ? "已恢复本机对话。" : "已恢复本机对话，保留了正在写的问题。") +
            "发送前可预览将附带的问答。"
        return true
    }
    func forget() {
        reset()
        visit = nil
        destination = nil
        position = 0
        attachInfo = true
        attachSubtitles = true
        spoilerSafe = false
        useSkills(nil)
    }
    func markAppended(_ id:UUID) {
        guard let index = turns.firstIndex(where:{ $0.id == id }) else { return }
        turns[index].appended = true
        message = "已加入本次会话的笔记草稿，尚未上传。"
    }
    func preview(part:String,duration:Int,cues:[Policy.Cue],permission:Policy.Permission,
                 sample:CompanionInsightPolicy.Sample?,cutoffMS:Int?) -> Preview? {
        guard let visit,currentTurn == nil,let destination,permission.visit == visit.id,
              permission.permitsTransfer(),
              permission.info == attachInfo,permission.subtitles == attachSubtitles,
              permission.model == destination.revision,permission.spoilerSafe == spoilerSafe,
              (permission.insight != nil) == (sample != nil),spoilerSafe == (cutoffMS != nil),
              !spoilerSafe || photos.isEmpty else { return nil }
        if let sample {
            guard finishedInsight != permission.insight,sample.authorized(for:visit,permission:permission) else {
                message = "样本来源已变化，请重新读取后预览。"
                return nil
            }
        }
        let item = visit.item
        let draft = question.trimmed
        let text = draft.isEmpty ? (sample?.kind.prompt ?? "") : draft
        guard !text.isEmpty,text.utf16.count <= Policy.questionLimit else {
            message = "请输入不超过 2,000 字的问题。"
            return nil
        }
        let valid = turns.compactMap { turn -> Policy.Turn? in
            guard turn.status == .complete else { return nil }
            return .init(question:turn.question,answer:turn.answer)
        }
        guard !reloadSkillsIfChanged() else {
            message = "伴读技能有变更，请重新预览。"
            return nil
        }
        let activeSkill = skillConfig?.select(question:text,pin:pinnedSkillID)
        let selectedCues = permission.subtitles && permission.track != nil ? cues : []
        guard let plan = Policy.plan(question:text,history:valid,title:permission.info ? item.title : "",
            description:permission.info ? item.details : "",part:permission.info ? part : "",
            position:position,duration:duration,cues:selectedCues,attachInfo:permission.info,
            attachSubtitles:permission.subtitles,customSystemPrompt:destination.systemPrompt,
            activeSkill:activeSkill,insight:sample,spoilerCutoffMS:cutoffMS) else {
            message = "问题为空、包含凭据或上下文过长，请检查输入或清空对话。"
            return nil
        }
        do { try CompanionImage.validate(photos) } catch {
            message = (error as? Failure)?.message ?? "图片不可用。"
            return nil
        }
        let request = plan.messages.enumerated().map { index,entry in
            CompanionModelMessage(role:entry.role,content:entry.content,
                                  images:index == plan.messages.count - 1 ? photos : [])
        }
        return Preview(permission:permission,destination:destination,question:text,draft:draft,cutoffMS:cutoffMS,
                       insightSummary:sample?.summary,peaks:sample?.peaks ?? [],position:position,
                       skillName:activeSkill?.name,previous:turns.last?.id,reference:plan.reference,request:request)
    }
    func send(_ approved:Preview,authorized:@escaping @MainActor @Sendable () -> Bool) {
        guard let visit,currentTurn == nil,approved.permission.visit == visit.id else { return }
        if let insight = approved.permission.insight,insight == finishedInsight { return }
        guard authorized(),approved.permission.permitsTransfer(),let destination,destination == approved.destination,
              approved.permission.info == attachInfo,approved.permission.subtitles == attachSubtitles,
              approved.permission.spoilerSafe == spoilerSafe,
              CompanionModel.active(scope:visit.scope) == destination,
              question.trimmed.utf8.elementsEqual(approved.draft.utf8),turns.last?.id == approved.previous,
              approved.request.last?.images == photos,!reloadSkillsIfChanged() else {
            refreshModel()
            message = "发送内容或授权已更改，请重新预览。"
            return
        }
        let request = approved.request
        let turn = Turn(question:approved.question,position:approved.position,
                        usedSkillName:approved.skillName,imageCount:photos.count,
                        insightSummary:approved.insightSummary,peaks:approved.peaks,spoilerSafe:approved.permission.spoilerSafe,
                        protectedUntilMS:approved.cutoffMS,privateTurn:approved.permission.privacy)
        photos.removeAll()
        turns.append(turn)
        currentTurn = turn.id
        activePermission = approved.permission
        activeCutoffMS = approved.cutoffMS
        question = ""
        message = nil
        runner = Task { @MainActor [weak self] in
            guard let self,self.currentTurn == turn.id,!Task.isCancelled else { return }
            defer {
                if self.currentTurn == turn.id {
                    if let index = self.turns.firstIndex(where:{ $0.id == turn.id }),
                       self.turns[index].status == .pending {
                        self.turns[index].answer = ""
                        self.turns[index].status = .stopped
                    }
                    if let id = approved.permission.insight { self.finishedInsight = id }
                    self.currentTurn = nil
                    self.activePermission = nil
                    self.activeCutoffMS = nil
                    self.runner = nil
                }
            }
            guard authorized(),approved.permission.permitsTransfer(),self.visit?.id == visit.id else { return }
            do {
                let value = try await CompanionModel.answer(scope:visit.scope,messages:request,
                    expected:destination.revision,authorized:{ [weak self] in
                        guard let self else { return false }
                        return self.currentTurn == turn.id && self.visit?.id == visit.id &&
                            self.destination == destination && authorized() && approved.permission.permitsTransfer()
                    }) { [weak self] partial in
                    guard let self,!Task.isCancelled,self.currentTurn == turn.id,
                          self.visit?.id == visit.id,self.destination == destination,authorized(),approved.permission.permitsTransfer(),
                          let index = self.turns.firstIndex(where:{ $0.id == turn.id }),
                          self.turns[index].status == .pending else { return }
                    self.turns[index].answer = partial
                }
                try Task.checkCancellation()
                guard self.currentTurn == turn.id,self.visit?.id == visit.id,self.destination == destination,
                      authorized(),approved.permission.permitsTransfer(),
                      let index = self.turns.firstIndex(where:{ $0.id == turn.id }) else { return }
                self.turns[index].answer = value
                self.turns[index].status = .complete
            } catch {
                guard self.currentTurn == turn.id,self.visit?.id == visit.id,!Task.isCancelled,
                      let index = self.turns.firstIndex(where:{ $0.id == turn.id }) else { return }
                guard authorized(),approved.permission.permitsTransfer(),self.destination == destination else { return }
                self.turns[index].answer = ""
                self.turns[index].status = .failed
                self.turns[index].failure = (error as? Failure)?.message ?? "伴读请求未完成，请稍后再试。"
                self.refreshModel()
            }
        }
    }
}

struct VideoCompanionSheet:View {
    typealias Policy = CompanionChatPolicy
    typealias Insight = CompanionInsightPolicy
    typealias Visit = VideoSummaryPolicy.Visit
    let visit:Visit
    let engine:Transport
    @Bindable var chat:VideoCompanionSession
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(CompanionChatPolicy.enabledKey) private var enabled = false
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    @AppStorage("dmWords") private var words = ""
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @State private var insight:CompanionInsightLoader.Request?
    @State private var reread:Insight.Kind?
    @State private var sample:Insight.Sample?
    @State private var sampling:Insight.Batch?
    @State private var samplingPaused = false
    @State private var skipped:Insight.Kind?
    @State private var sheet:Panel?
    @State private var askReset = false
    @State private var picked:PhotosPickerItem?
    @State private var imageJob:Task<Void,Never>?
    @State private var imageTicket:UUID?
    @State private var trackID:String?
    @State private var rows:[Policy.Cue] = []
    @State private var loaded:Selection?
    @State private var fetching = false
    @State private var captionIssue:String?
    @State private var retry = 0
    @State private var copied:UUID?
    @FocusState private var editing:Bool
    private enum Panel:Identifiable {
        case settings,summary,history,note(VideoNoteDraftInput),review(VideoCompanionSession.Preview)
        var id:String {
            switch self {
            case .settings:return "settings"
            case .summary:return "summary"
            case .history:return "history"
            case .note(let input):return input.id.uuidString
            case .review(let preview):return preview.id.uuidString
            }
        }
    }
    private struct Selection:Equatable {
        let visit:UUID
        let identity:UUID
        let revision:UUID
        let track:CaptionTrack?
        let retry:Int
    }
    private var current:Bool {
        enabled && !library.privacy.locked && !library.showLogin && library.activeVideo === engine && !engine.live && !engine.offline &&
            chat.visit?.id == visit.id && visit.owns(engine.source,seat:engine.seat.detail,
                scope:library.historyScope,loggedIn:library.account?.id)
    }
    private var duration:Int {
        max(0,Int(exactly:engine.surfaceDuration.rounded(.up)) ?? visit.item.duration)
    }
    private var part:VideoSummaryPolicy.Part {
        VideoSummaryPolicy.Part(visit.item.cid,in:engine.parts.map(\.id))
    }
    private var partTitle:String {
        guard part.count > 1 else { return "" }
        let name = engine.parts.first { $0.id == visit.item.cid }?.title ?? ""
        return "P\(part.index+1) " + name
    }
    private var selected:CaptionTrack? {
        let session = engine.subtitles
        return session.tracks.first { $0.id == trackID } ?? session.primary ??
            session.tracks.first { $0.chinese } ?? session.tracks.first
    }
    private var selection:Selection? {
        guard current,chat.destination != nil,chat.attachSubtitles else { return nil }
        return Selection(visit:visit.id,identity:engine.subtitles.identity,
                         revision:engine.subtitles.timingRevision,track:selected,retry:retry)
    }
    private var permission:Policy.Permission? {
        guard current,contextValid,let destination = chat.destination else { return nil }
        return .init(visit:visit.id,model:destination.revision,info:chat.attachInfo,subtitles:chat.attachSubtitles,
                     session:engine.subtitles.identity,revision:engine.subtitles.timingRevision,track:selected?.id,
                     insight:insight?.id,spoilerSafe:chat.spoilerSafe,privacy:privateMode,filters:insight?.filters)
    }
    private var durationMS:Int {
        let actual = engine.surfaceDuration > 0 ? engine.surfaceDuration : Double(visit.item.duration)
        return max(0,Int(exactly:(actual*1000).rounded(.up)) ?? 0)
    }
    private var clockMS:Int? {
        guard let ms = Int(exactly:(engine.surfaceClock*1000).rounded(.down)),ms >= 0 else { return nil }
        return durationMS > 0 ? min(ms,durationMS) : ms
    }
    private var contextValid:Bool {
        if let insight {
            guard insight.visit.id == visit.id,insight.privacy == privateMode,
                  insight.spoilerSafe == chat.spoilerSafe else { return false }
            if let sample,sample.source != insight.source { return false }
            if insight.kind.needsDanmaku {
                guard let source = insight.bulletSource,source == engine.companionBulletSource else { return false }
            }
            guard insight.filters.matches(rules:rules,words:words,contentFilter:contentFilter) else { return false }
        }
        if chat.spoilerSafe {
            var cutoff = chat.activeCutoffMS ?? insight?.anchorMS
            if case .review(let preview)? = sheet { cutoff = preview.cutoffMS }
            if let cutoff { return (clockMS ?? -1) >= cutoff }
        }
        return true
    }
    private func clearInsight(skip:Bool = false) {
        if let insight { CompanionInsightLoader.revoke(insight) }
        reread = nil
        skipped = skip ? insight?.kind : nil
        sample = nil
        sampling = nil
        samplingPaused = false
        insight = nil
    }
    private func invalidateSample() {
        guard current else { return }
        let sending = chat.activePermission?.insight != nil
        let refusal = insight?.kind.needsDanmaku == true ? engine.companionBulletRestriction : nil
        let retry = insight?.kind
        if case .review? = sheet { sheet = nil }
        chat.stop()
        clearInsight()
        if refusal == nil,let retry,retry.allowed(spoilerSafe:chat.spoilerSafe) { reread = retry }
        chat.message = refusal?.message ?? (sending ?
            "样本授权已变化，已停止本轮生成。已经发送的内容无法撤回。" :
            "播放位置或过滤设置已变化，已移除本轮样本。")
    }
    private func selectInsight(_ kind:Insight.Kind?) {
        guard current,phase == .active,chat.currentTurn == nil else { return }
        editing = false
        clearInsight(skip:kind == nil)
        chat.message = nil
        guard let kind,kind.allowed(spoilerSafe:chat.spoilerSafe) else { return }
        let bulletSource = kind.needsDanmaku ? engine.companionBulletSource : nil
        if kind.needsDanmaku,bulletSource?.offline != false {
            chat.message = engine.companionBulletRestriction?.message ?? "当前分 P 暂时无法读取在线弹幕。"
            return
        }
        let timed = kind == .memes || chat.spoilerSafe
        let anchor = timed ? clockMS : nil
        guard !timed || anchor != nil else {
            chat.message = "请在播放就绪后重试。"
            return
        }
        if let ms = clockMS { chat.position = ms/1000 }
        let filters = Insight.Filters(kind:kind,rules:rules,words:words,contentFilter:contentFilter)
        guard filters.current(),let unified = try? filters.policy() else {
            reread = kind
            chat.message = "过滤设置已更改或暂时无法读取，请检查后重试。"
            return
        }
        let request = CompanionInsightLoader.Request(visit:visit,kind:kind,durationMS:durationMS,anchorMS:anchor,
                        spoilerSafe:chat.spoilerSafe,privacy:privateMode,
                        filters:filters,unified:unified,
                        bulletSource:bulletSource)
        sampling = Insight.Batch(request.key)
        insight = request
    }
    private func pauseSampling(_ request:CompanionInsightLoader.Request) {
        guard current,contextValid,phase == .active,sheet == nil,chat.currentTurn == nil,
              request.id == insight?.id,sample == nil,!samplingPaused,
              let sampling,sampling.key == request.key,sampling.done < sampling.numbers.count else { return }
        guard request.filters.current() else { invalidateSample(); return }
        samplingPaused = true
        CompanionInsightLoader.revoke(request)
    }
    private func continueSampling(_ request:CompanionInsightLoader.Request) {
        guard current,phase == .active,sheet == nil,chat.currentTurn == nil,request.id == insight?.id,
              samplingPaused || sample != nil,let sampling else { return }
        guard contextValid,request.filters.current(),let remaining = sampling.continuing(request.key) else {
            invalidateSample()
            return
        }
        // Keep the original time range. A new read and preview are needed
        // even when only one failed segment or the latest page was missing.
        CompanionInsightLoader.revoke(request)
        sample = nil
        self.sampling = remaining
        samplingPaused = false
        chat.message = nil
        insight = request.continuation()
    }
    private func loadInsight(_ request:CompanionInsightLoader.Request?) async {
        guard let request,request.id == insight?.id,sample == nil,!samplingPaused,current,contextValid,!Task.isCancelled else { return }
        do {
            let value = try await CompanionInsightLoader.load(request,continuing:request.resuming ? sampling : nil,
                progress:{ value in
                    guard request.id == insight?.id,!samplingPaused,current,contextValid,phase != .background,
                          value.key == request.key,request.filters.current() else { return }
                    sampling = value
                }) {
                request.id == insight?.id && !samplingPaused && current && contextValid && phase != .background
            }
            guard !Task.isCancelled,!samplingPaused,request.id == insight?.id,current,contextValid,phase != .background,
                  value.source == request.source else { return }
            guard request.filters.current() else { invalidateSample(); return }
            // Only recoverable missing portions may survive. A terminal
            // restriction must discard any sibling replies already received.
            if let progress = sampling,progress.failed.isEmpty || progress.done != progress.numbers.count {
                sampling = nil
            }
            sample = value
        } catch {
            guard !Task.isCancelled,!samplingPaused,request.id == insight?.id,current,phase != .background else { return }
            guard contextValid,request.filters.current() else { invalidateSample(); return }
            if let target = request.bulletSource,target == engine.companionBulletSource,
               let refusal = Danmaku.restriction(error) {
                clearInsight()
                engine.noteBulletRefusal(error,target:target)
                chat.message = refusal.message
                return
            }
            clearInsight()
            reread = request.kind
            chat.message = "本次读取已取消，请按当前位置重新选择。"
        }
    }
    private func stopForChange() {
        if case .review? = sheet { sheet = nil }
        if let active = chat.activePermission,active != permission,chat.visit?.id == visit.id {
            chat.stop()
            chat.message = "伴读授权或字幕已变化，已停止本轮生成。已经发送的内容无法撤回。"
        }
    }
    private func load(_ value:Selection?) async {
        guard !Task.isCancelled else { return }
        loaded = nil
        rows = []
        captionIssue = nil
        fetching = false
        guard let value,let track = value.track,current else { return }
        fetching = true
        defer { if !Task.isCancelled,selection == value { fetching = false; loaded = value } }
        do {
            var lines = engine.subtitles.rows(track)
            if lines.isEmpty,let url = track.url,CaptionTrack.trusted(url) {
                lines = try await Service.shared.captionLines(track)
            }
            guard !Task.isCancelled,current,selection == value else { return }
            rows = lines.compactMap { line in
                guard line.start.isFinite,line.start >= 0,let ms = Int(exactly:(line.start*1000).rounded()),
                      !line.text.trimmed.isEmpty else { return nil }
                return Policy.Cue(startMS:ms,text:line.text,endMS:Int(exactly:(line.end*1000).rounded(.up)))
            }
            if rows.isEmpty { captionIssue = "当前字幕没有可用的文字。" }
        } catch {
            if !Task.isCancelled,current,selection == value { captionIssue = "未能读取这条字幕。" }
        }
    }
    private func seek(_ seconds:Int,session:UUID?) {
        let watched = Policy.watchedLimit(protectedUntilMS:nil,spoilerSafe:chat.spoilerSafe,clockMS:clockMS)
        guard Policy.allowsTimestamp(seconds,watchedMS:watched) else {
            chat.message = "防剧透已阻止跳到未播放的位置。"
            return
        }
        guard current,phase == .active,engine.surfaceSeekable,session == engine.dlna.sessionID,
              !engine.storySwitching,!engine.controlsLocked,engine.storyPrompt == nil,
              let target = VideoSummaryPolicy.target(seconds,duration:engine.surfaceDuration) else {
            chat.message = "当前无法跳到这个时间点。"
            return
        }
        engine.surfaceSeek(target,session:session)
        chat.position = seconds
        editing = false
    }
    private func append(_ turn:VideoCompanionSession.Turn) {
        guard current,phase == .active,turn.status == .complete,!turn.appended else { return }
        let stamp = VideoNoteStamp(seconds:turn.position,cid:visit.item.cid,index:part.index,
            cidCount:part.count,label:VideoNote.stamp(turn.position))
        let text = VideoNoteText(text:"问：" + turn.question + "\n" + turn.answer)
        guard let input = VideoNoteDraftInput(id:turn.id,scope:visit.scope,aid:visit.item.aid,cid:visit.item.cid,
                                               blocks:[.stamp(stamp),.text(text)]) else {
            chat.message = "请登录后再加入视频笔记草稿。"
            return
        }
        editing = false
        sheet = .note(input)
    }
    private var header:some View {
        Section {
            VStack(alignment:.leading,spacing:6) {
                Text(visit.item.title).font(.headline).lineLimit(2)
                if !partTitle.isEmpty { Text(partTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack {
                    Text(VideoNote.stamp(chat.position)).monospacedDigit()
                    Spacer()
                    Button("更新播放位置",systemImage:"arrow.clockwise") {
                        guard current,let seconds = Int(exactly:engine.surfaceClock.rounded(.down)) else { return }
                        chat.position = max(0,seconds)
                    }.buttonStyle(.borderless)
                }.font(.subheadline)
            }
            if let target = chat.destination,!target.systemPrompt.isEmpty {
                DisclosureGroup("发送时附上自定义提示词") {
                    Text(verbatim:target.systemPrompt).font(.footnote).privacySensitive()
                }
            }
            CompanionSkillControls(chat:chat,authorized:{ current })
            Toggle(chat.spoilerSafe ? "附上已播放时间" : "附上视频信息",isOn:$chat.attachInfo)
            Toggle("附上字幕片段",isOn:$chat.attachSubtitles)
            if chat.destination != nil,chat.attachSubtitles {
                if let chosen = selected {
                    Picker("字幕",selection:Binding(get:{ chosen.id },set:{ trackID = $0 })) {
                        ForEach(engine.subtitles.tracks) { Text($0.label).tag($0.id) }
                    }
                    if fetching { ProgressView("读取字幕中") }
                    else if let captionIssue {
                        VStack(alignment:.leading,spacing:8) {
                            Text(captionIssue)
                            HStack {
                                Button("重试") { retry += 1 }
                                Spacer()
                                Button("不附字幕继续") { chat.attachSubtitles = false }
                            }.buttonStyle(.borderless)
                        }.font(.footnote)
                    } else {
                        Text(chat.spoilerSafe ? "仅附上截至提问时已经播放完的字幕。" : "已读取 \(rows.count) 条，将按所选范围截取字幕。")
                            .font(.footnote)
                    }
                } else { Text("当前没有可用字幕，仅发送其他已选内容。").font(.footnote).foregroundStyle(.secondary) }
            }
            Button { editing = false; sheet = .settings } label: {
                HStack {
                    Label("伴读模型",systemImage:"slider.horizontal.3")
                    Spacer()
                    Text(chat.destination?.model ?? "设置模型").lineLimit(1)
                }
            }.disabled(chat.currentTurn != nil)
            if let target = chat.destination {
                Button {
                    guard current,phase == .active,imageTicket == nil else { return }
                    chat.cycleEffort(target.revision)
                } label: {
                    HStack {
                        Label("思考强度",systemImage:"brain")
                        Spacer()
                        Text(target.effort.label)
                        Image(systemName:"arrow.triangle.2.circlepath")
                    }
                }
                .accessibilityIdentifier("companion-cycle-effort")
                .accessibilityHint("切换到服务商支持的下一档，保留当前温度偏好")
                .disabled(chat.currentTurn != nil || imageTicket != nil)
            }
        } footer: {
            if let target = chat.destination,chat.spoilerSafe {
                Text("发送到 \(target.host)。本轮不附带视频标题、简介、历史对话、图片或未播放的字幕，可能产生费用。")
            } else if let target = chat.destination {
                Text("发送到 \(target.host)。包含本次问题、最近最多 6 轮已完成对话和所选内容，可能产生费用。请勿输入账号凭据。")
            } else {
                Text("先设置自己的模型和 API 密钥。也可以直接查看哔哩哔哩提供的 AI 视频总结。")
            }
        }
    }
    private var insights:some View {
        Section {
            Toggle("防剧透",isOn:Binding(get:{ chat.spoilerSafe },set:{ value in
                guard current,chat.currentTurn == nil else { return }
                clearInsight()
                clearImages()
                chat.spoilerSafe = value
                if let ms = clockMS { chat.position = ms/1000 }
                chat.message = nil
            }))
            if chat.spoilerSafe {
                Text("仅分析已播放部分。暂停附带评论、弹幕原文、图片和旧对话，可手动输入想问的梗。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:125))],spacing:8) {
                ForEach(Insight.Kind.allCases.filter { $0.allowed(spoilerSafe:chat.spoilerSafe) },id:\.self) { kind in
                    Button {
                        selectInsight(insight?.kind == kind ? nil : kind)
                    } label: {
                        Text(kind.rawValue).frame(maxWidth:.infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(insight?.kind == kind ? Color.accentColor : Color.secondary)
                    .accessibilityAddTraits(insight?.kind == kind ? .isSelected : [])
                }
            }
            if let insight,contextValid {
                let session = engine.dlna.sessionID
                CompanionInsightPreview(kind:insight.kind,sample:sample,host:chat.destination?.host,
                    batch:sampling,paused:samplingPaused,
                    pause:{ pauseSampling(insight) },resume:{ continueSampling(insight) },
                    select:{ kind in
                        guard self.insight?.id == insight.id else { return }
                        selectInsight(kind)
                    },seek:{ time in
                        guard self.insight?.id == insight.id,contextValid else { return }
                        seek(time,session:session)
                    }).id(insight.id)
            } else if let reread,reread.allowed(spoilerSafe:chat.spoilerSafe) {
                Button("重新读取\(reread.rawValue)",systemImage:"arrow.clockwise") {
                    guard insight == nil,self.reread == reread else { return }
                    selectInsight(reread)
                }
                .accessibilityIdentifier("companion-insight-reread")
            }
        } header: {
            Text("本轮样本")
        } footer: {
            Text("选择后从哔哩哔哩读取样本，可在本地查看。仅在确认发送时附给模型。")
        }
    }
    private func cardAction(_ action:CompanionCardPolicy.Action,turn:VideoCompanionSession.Turn,session:UUID?) {
        guard current,contextValid,phase == .active,sheet == nil,
              !chat.spoilerSafe,!turn.spoilerSafe,turn.protectedUntilMS == nil,
              turn.insightSummary == nil,turn.usedSkillName == nil,turn.privateTurn == privateMode,
              privateMode == UserDefaults.standard.bool(forKey:"privateMode"),
              chat.turns.contains(where:{ $0.id == turn.id && $0.status == .complete }),
              let destination = chat.destination,CompanionModel.active(scope:visit.scope) == destination
        else { return }
        switch action {
        case .seek(_,let seconds):
            guard CompanionCardPolicy.seekable(seconds,duration:duration) else { return }
            seek(seconds,session:session)
        case .followup(_,let prompt):
            guard chat.currentTurn == nil,chat.question.isEmpty,imageTicket == nil,
                  !prompt.trimmed.isEmpty,prompt.utf16.count <= Policy.questionLimit,
                  !Policy.containsSensitiveSecret(prompt) else { return }
            chat.question = prompt
            editing = true
        }
    }
    private func blocks(_ turn:VideoCompanionSession.Turn) -> [CompanionCardPolicy.Block] {
        guard !chat.spoilerSafe,!turn.spoilerSafe,turn.protectedUntilMS == nil,
              turn.insightSummary == nil,turn.usedSkillName == nil else { return [.text(turn.answer)] }
        return CompanionCardPolicy.blocks(turn.answer,duration:duration,streaming:turn.status == .pending)
    }
    private func answer(_ parts:[CompanionCardPolicy.Block],turn:VideoCompanionSession.Turn,session:UUID?) -> some View {
        ForEach(parts.indices,id:\.self) { index in
            switch parts[index] {
            case .text(let value):
                Text(verbatim:value).textSelection(.enabled).lineSpacing(3)
            case .pending:
                Label("正在整理卡片",systemImage:"rectangle.stack").font(.footnote).foregroundStyle(.secondary)
            case .card(let card):
                CompanionCardView(card:card,
                    canAsk:turn.status == .complete && chat.currentTurn == nil && chat.question.isEmpty && imageTicket == nil,
                    canSeek:turn.status == .complete && engine.surfaceSeekable,
                    perform:{ action in cardAction(action,turn:turn,session:session) })
                    .id(turn.id.uuidString + "-" + String(index))
            }
        }
    }
    @ViewBuilder private func bubble(_ turn:VideoCompanionSession.Turn) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(turn.question).fontWeight(.semibold).textSelection(.enabled)
                Spacer()
                Text(VideoNote.stamp(turn.position)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let name = turn.usedSkillName {
                Label(name,systemImage:"wand.and.stars").font(.caption).foregroundStyle(.secondary)
            }
            if let summary = turn.insightSummary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            if turn.imageCount > 0 {
                Label("本轮附图 \(turn.imageCount) 张，重新编辑时需另选",systemImage:"photo")
                    .font(.caption).foregroundStyle(.secondary)
            }
            switch turn.status {
            case .pending:
                if !turn.answer.isEmpty {
                    answer(blocks(turn),turn:turn,session:engine.dlna.sessionID)
                }
                ProgressView("正在生成回答").controlSize(.small)
            case .failed,.stopped:
                if let failure = turn.failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Text(turn.status == .stopped ? "已停止生成" : "生成失败")
                    Spacer()
                    Button("重新编辑") {
                        guard current,phase == .active,chat.currentTurn == nil,chat.question.isEmpty,
                              chat.turns.contains(where:{ $0.id == turn.id }) else { return }
                        chat.question = turn.question
                        editing = true
                    }
                        .disabled(chat.currentTurn != nil || !chat.question.isEmpty)
                }.font(.footnote)
            case .complete:
                let parts = blocks(turn)
                let plain = parts.compactMap { block -> String? in
                    if case .text(let text) = block { return text }
                    return nil
                }.joined(separator:"\n")
                let session = engine.dlna.sessionID
                answer(parts,turn:turn,session:session)
                let watched = Policy.watchedLimit(protectedUntilMS:turn.protectedUntilMS,spoilerSafe:chat.spoilerSafe,
                                                 clockMS:chat.spoilerSafe ? clockMS : nil)
                let markers:[Int] = turn.insightSummary != nil ? [] :
                    Policy.timestamps(plain,duration:duration,watchedMS:watched)
                let visible = turn.peaks.filter { Policy.allowsTimestamp($0.second,watchedMS:watched) }
                CompanionPeakButtons(peaks:visible,seek:{ seek($0,session:session) })
                if !markers.isEmpty {
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            ForEach(markers,id:\.self) { time in
                                Button(VideoNote.stamp(time),systemImage:"play.circle") { seek(time,session:session) }
                                    .disabled(VideoSummaryPolicy.target(time,duration:engine.surfaceDuration) == nil)
                            }
                        }.font(.caption.monospacedDigit()).buttonStyle(.bordered)
                    }
                }
                Button(copied == turn.id ? "已复制" : "复制回答",systemImage:"doc.on.doc") {
                    guard current,phase == .active else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text":turn.answer]],options:[.localOnly:true])
                    copied = turn.id
                }
                if library.account != nil,visit.item.aid > 0 {
                    Button(turn.appended ? "已加入笔记草稿" : "加入笔记草稿",systemImage:"note.text.badge.plus") {
                        append(turn)
                    }.disabled(turn.appended || chat.currentTurn != nil)
                }
            }
        }.buttonStyle(.borderless)
    }
    private func cancelImage() {
        imageTicket = nil
        imageJob?.cancel()
        imageJob = nil
        picked = nil
    }
    private func clearImages() {
        cancelImage()
        if chat.visit?.id == visit.id { chat.photos.removeAll() }
    }
    private var canAttach:Bool {
        !chat.spoilerSafe && chat.photos.count < CompanionImage.maxCount && imageTicket == nil && chat.currentTurn == nil &&
            chat.destination != nil
    }
    private func insertImage(_ photo:PhotosPickerItem?) {
        guard current,canAttach,let destination = chat.destination else { picked = nil; return }
        let output = engine.player.currentItem
        let ticket = UUID()
        imageTicket = ticket
        editing = false
        chat.message = nil
        imageJob = Task { @MainActor in
            defer {
                if ticket == imageTicket {
                    picked = nil
                    imageJob = nil
                    imageTicket = nil
                }
            }
            func valid() -> Bool {
                !Task.isCancelled && imageTicket == ticket && current && chat.currentTurn == nil &&
                    chat.destination == destination && (photo != nil || (output != nil &&
                        output === engine.player.currentItem && phase == .active &&
                        PlayerFramePreview.available(engine,library:library)))
            }
            guard valid() else { return }
            do {
                let bytes:Data
                if let photo {
                    guard let data = try await photo.loadTransferable(type:Data.self) else {
                        throw Failure("无法读取相册图片。")
                    }
                    bytes = data
                } else {
                    let frame = try await engine.currentFrame()
                    guard valid() else { return }
                    guard let data = frame.jpegData(compressionQuality:0.94) else {
                        throw Failure("这帧画面暂时不能附加。")
                    }
                    bytes = data
                }
                guard valid() else { return }
                let result = try await CompanionImage.prepare(bytes)
                guard valid() else { return }
                try CompanionImage.validate(chat.photos + [result])
                chat.photos.append(result)
            } catch is CancellationError {
            } catch {
                if valid() { chat.message = (error as? Failure)?.message ?? "未能添加图片，请重试。" }
            }
        }
    }
    @ViewBuilder private var attachments:some View {
        if chat.currentTurn == nil,!chat.spoilerSafe,let target = chat.destination {
            HStack(spacing:14) {
                PhotosPicker(selection:$picked,matching:.images) {
                    Label("选图",systemImage:"photo")
                }.disabled(!canAttach)
                Button("截当前帧",systemImage:"viewfinder") { insertImage(nil) }
                    .disabled(!canAttach || phase != .active || !PlayerFramePreview.available(engine,library:library))
                Spacer()
                if imageTicket != nil {
                    ProgressView().controlSize(.small)
                    Button("取消") { cancelImage() }
                } else {
                    Text("\(chat.photos.count)/\(CompanionImage.maxCount)").monospacedDigit()
                }
            }.buttonStyle(.borderless).font(.subheadline)
            if !chat.photos.isEmpty {
                HStack {
                    ForEach(chat.photos) { image in
                        Button {
                            chat.photos.removeAll { $0.id == image.id }
                        } label: {
                            if let preview = UIImage(data:image.jpeg) {
                                Image(uiImage:preview).resizable().scaledToFit().frame(width:84,height:54)
                                    .clipShape(RoundedRectangle(cornerRadius:6))
                                    .overlay(alignment:.topTrailing) {
                                        Image(systemName:"xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white,.black.opacity(0.65))
                                    }
                            } else { Label("移除",systemImage:"xmark.circle") }
                        }.accessibilityLabel("移除 \(image.width) × \(image.height) 图片")
                    }
                    VStack(alignment:.leading,spacing:2) {
                        Text("发送后仅本次向 \(target.host) 附图。")
                        if CompanionModelPolicy.supportsVision(target.model) == false {
                            Text("此模型可能不支持图片。").foregroundStyle(.orange)
                        }
                    }.font(.caption)
                }
            }
        }
    }
    private var editor:some View {
        VStack(alignment:.leading,spacing:8) {
            if let message = chat.message {
                HStack {
                    Text(message).font(.footnote).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("关闭提示",systemImage:"xmark.circle.fill") { chat.message = nil }.labelStyle(.iconOnly)
                }
            }
            attachments
            HStack(alignment:.bottom) {
                TextField(sample?.ready == true ? "留空使用\(sample?.kind.rawValue ?? "")默认问题" : "想了解视频中的哪一段？",text:Binding(get:{ chat.question },set:{
                    chat.question = Policy.limited($0,to:Policy.questionLimit)
                }),axis:.vertical).lineLimit(1...5).textFieldStyle(.roundedBorder).focused($editing)
                if chat.currentTurn != nil {
                    Button("停止",systemImage:"stop.circle.fill") { chat.stop() }.buttonStyle(.bordered)
                } else if chat.destination == nil {
                    Button("设置模型") { editing = false; sheet = .settings }.buttonStyle(.bordered)
                } else {
                    Button("预览",systemImage:"paperplane") {
                        guard let permission,phase == .active,readyToSend else { return }
                        editing = false
                        if insight == nil,let kind = Insight.Kind.requested(chat.question),
                           skipped != kind,kind.allowed(spoilerSafe:chat.spoilerSafe) {
                            selectInsight(kind)
                            return
                        }
                        let cutoff = chat.spoilerSafe ? clockMS : nil
                        if let ms = clockMS { chat.position = ms/1000 }
                        if let preview = chat.preview(part:partTitle,duration:duration,
                            cues:chat.attachSubtitles && loaded == selection ? rows : [],permission:permission,
                            sample:sample,cutoffMS:cutoff) {
                            sheet = .review(preview)
                        }
                    }.buttonStyle(.borderedProminent).disabled(!readyToSend)
                }
            }
        }.padding(.horizontal).padding(.vertical,8).background(.bar)
    }
    private var readyToSend:Bool {
        imageTicket == nil && chat.destination != nil && !fetching && contextValid &&
            (!chat.spoilerSafe || clockMS != nil) &&
            (insight == nil ? !chat.question.trimmed.isEmpty :
                sample?.ready == true && chat.finishedInsight != insight?.id) &&
            (!chat.attachSubtitles || selected == nil || (loaded == selection && captionIssue == nil))
    }
    private func review(_ preview:VideoCompanionSession.Preview) -> some View {
        let expected = preview.permission
        return NavigationStack {
            List {
                Section {
                    LabeledContent("服务地址",value:preview.destination.host)
                    LabeledContent("模型",value:preview.destination.model)
                    LabeledContent("思考强度",value:preview.destination.effort.label)
                    if let summary = preview.insightSummary { LabeledContent("本轮样本",value:summary) }
                    if let cutoff = preview.cutoffMS { LabeledContent("防剧透",value:"截至 " + VideoNote.stamp(cutoff/1000)) }
                    if expected.info {
                        LabeledContent("播放位置",value:VideoNote.stamp(preview.position))
                    }
                    if let anchor = preview.reference?.excerptAnchor {
                        LabeledContent("长字幕截取锚点",value:VideoNote.stamp(anchor))
                        Text("字幕过长，已按五分钟区间的起点选取附近内容。下方显示本次实际附带的片段。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("仅向该服务发送下面的文字和图片，可能产生费用。播放继续时，本次内容保持不变。")
                }
                ForEach(preview.request.indices,id:\.self) { index in
                    let entry = preview.request[index]
                    let latest = index == preview.request.count - 1
                    Section {
                        if latest {
                            Text(verbatim:entry.content).textSelection(.enabled)
                            ForEach(entry.images) { photo in
                                if let preview = UIImage(data:photo.jpeg) {
                                    Image(uiImage:preview).resizable().scaledToFit().frame(maxHeight:220)
                                }
                            }
                        } else if entry.role == "system",let reference = preview.reference,
                                  entry.content == reference.content {
                            // Display the exact two parts of the approved
                            // system message. Never hide elected video data
                            // in the collapsed instructions disclosure.
                            DisclosureGroup("系统提示与技能") {
                                Text(verbatim:reference.instructions).textSelection(.enabled)
                            }
                            Text(verbatim:reference.data).textSelection(.enabled)
                                .accessibilityIdentifier("companion-read-only-reference")
                        } else {
                            DisclosureGroup(entry.role == "system" ? "系统提示与技能" :
                                (entry.role == "assistant" ? "历史回答" : "历史提问")) {
                                Text(verbatim:entry.content).textSelection(.enabled)
                            }
                        }
                    } header: {
                        if latest { Text("本次提问及所选内容") }
                        else if entry.role == "system",preview.reference != nil { Text("本轮只读参考资料") }
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("确认本次发送").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("返回编辑") { sheet = nil } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("发送一次") {
                        guard phase == .active,sheet?.id == preview.id,permission == expected,readyToSend else { return }
                        sheet = nil
                        chat.send(preview,authorized:{ phase != .background && permission == expected })
                    }.disabled(permission != expected || !readyToSend || phase != .active)
                        .accessibilityIdentifier("companion-send-confirmed")
                }
            }
        }
    }
    private var canBrowseHistory:Bool {
        current && !privateMode && !chat.spoilerSafe && library.account != nil &&
            chat.currentTurn == nil && chat.destination != nil && imageTicket == nil && chat.photos.isEmpty && insight == nil
    }
    @ViewBuilder private func panel(_ value:Panel) -> some View {
        if current {
            switch value {
            case .review(let preview):
                if permission == preview.permission { review(preview) }
            case .settings:
                NavigationStack { CompanionModelSettings(scope:visit.scope) }
            case .summary:
                VideoSummary(visit:visit,engine:engine)
            case .history:
                if canBrowseHistory {
                    CompanionHistory(visit:visit,chat:chat,authorized:{
                        canBrowseHistory && phase == .active && sheet?.id == "history"
                    },restore:{ choice in
                        guard canBrowseHistory,phase == .active,sheet?.id == "history",
                              chat.restoreHistory(choice,for:visit) else { return false }
                        sheet = nil
                        return true
                    })
                }
            case .note(let input):
                VideoNoteSheet(item:visit.item,time:chat.position,summaryPart:part,frameValid:{ current },
                    draftInput:input,onDraftApplied:{ id in
                        if current { chat.markAppended(id) }
                    },timestampProvider:{
                        guard current,let seconds = Int(exactly:engine.surfaceClock.rounded(.down)),seconds >= 0 else { return nil }
                        return .init(seconds:seconds,cid:visit.item.cid,index:part.index,cidCount:part.count,
                                     label:VideoNote.stamp(seconds))
                    })
            }
        }
    }
    private var conversation:some View {
        ScrollViewReader { scroll in
            List {
                header
                if chat.currentTurn == nil { insights }
                if chat.turns.isEmpty,chat.destination != nil,chat.question.isEmpty,insight == nil {
                    Section("可以这样问") {
                        ForEach(Policy.suggestions(subtitles:chat.attachSubtitles && !rows.isEmpty && loaded == selection),
                                id:\.self) { text in
                            Button(text) {
                                guard current,phase == .active,chat.question.isEmpty else { return }
                                chat.question = text
                                editing = true
                            }
                        }
                    }
                }
                if !chat.turns.isEmpty {
                    Section("本次对话") {
                        ForEach(chat.turns) { turn in bubble(turn).id(turn.id) }
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
                .onChange(of:insight?.id) {
                    if let id = insight?.id { scroll.scrollTo(id,anchor:.top) }
                }
                .onChange(of:chat.finishedInsight) {
                    // A fast reply can pass through pending before SwiftUI
                    // renders. Retire only the sample consumed by this turn.
                    if let id = chat.finishedInsight,id == insight?.id { clearInsight() }
                }
                .onChange(of:chat.currentTurn) {
                    if let last = chat.turns.last { scroll.scrollTo(last.id,anchor:.top) }
                }
        }
    }
    var body:some View {
        NavigationStack {
            if current {
                conversation
                    .navigationTitle("视频伴读")
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge:.bottom,spacing:0) { editor }
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction) { Button("完成") { chat.stop(); dismiss() } }
                        ToolbarItem(placement:.primaryAction) {
                            Menu {
                                Button("官方 AI 视频总结",systemImage:"sparkles") { editing = false; sheet = .summary }
                                if canBrowseHistory {
                                    Button("本机历史与保存",systemImage:"clock.arrow.circlepath") {
                                        guard canBrowseHistory,phase == .active else { return }
                                        editing = false
                                        sheet = .history
                                    }
                                }
                                Button("新对话",systemImage:"square.and.pencil") { askReset = true }
                                    .disabled(chat.turns.isEmpty && chat.question.isEmpty && chat.photos.isEmpty && imageTicket == nil && insight == nil)
                            } label: { Label("伴读操作",systemImage:"ellipsis.circle") }
                        }
                    }
                    .confirmationDialog("清空本次对话并重新开始？",isPresented:$askReset,titleVisibility:.visible) {
                        Button("新对话",role:.destructive) { clearInsight(); clearImages(); chat.reset() }
                    }
            }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .sheet(item:$sheet,onDismiss:{ if current { chat.refreshModel() } }) { panel($0) }
        .task(id:selection) { [selection] in await load(selection) }
        .task(id:insight?.id) { [insight] in await loadInsight(insight) }
        .onChange(of:chat.question) { skipped = nil }
        .onChange(of:contextValid) {
            guard !contextValid,current else { return }
            invalidateSample()
        }
        .onChange(of:privateMode) {
            clearInsight()
            clearImages()
            if chat.visit?.id == visit.id { chat.reset() }
            sheet = nil
        }
        .onChange(of:current,initial:true) {
            if !current {
                clearInsight()
                if chat.visit?.id == visit.id { chat.forget() }
                sheet = nil
                dismiss()
            }
        }
        .onChange(of:picked) {
            if let picked { insertImage(picked) }
        }
        .onChange(of:chat.destination?.conversation) {
            clearImages()
            if case .history? = sheet { sheet = nil }
        }
        .onChange(of:permission) { stopForChange() }
        .onReceive(NotificationCenter.default.publisher(for:CompanionModel.changed)) { update in
            if update.object as? Int == visit.scope.primary,chat.visit?.id == visit.id {
                chat.stop()
                chat.refreshModel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:CompanionSkillStore.changed)) { update in
            guard update.object as? Int == visit.scope.primary,chat.visit?.id == visit.id,
                  chat.reloadSkillsIfChanged() else { return }
            if case .review? = sheet { sheet = nil }
            if chat.currentTurn != nil {
                chat.stop()
                chat.message = "伴读技能已变化，已停止本轮生成。"
            }
        }
        .onChange(of:phase) {
            if phase == .background {
                let interrupted = sample == nil && chat.currentTurn == nil ? insight?.kind : nil
                clearInsight()
                if let interrupted,current {
                    reread = interrupted
                    chat.message = "已停止后台取样并移除本轮内容。返回后可按当前播放位置重新读取。"
                }
                if case .review? = sheet { sheet = nil }
                if chat.visit?.id == visit.id { chat.stop() }
                clearImages()
            }
        }
        .onDisappear {
            if case .review? = sheet { return }
            if case .history? = sheet { return }
            clearInsight()
            clearImages()
            if chat.visit?.id == visit.id { chat.stop() }
        }
    }
}
