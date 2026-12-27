// GPL-3.0 · VideoDetailOverlayHost, VideoPlaybackViewModel, DanmakuContextMenu,
// DanmakuReportForm and PiliDanmakuReportActions.
import SwiftUI

@MainActor @Observable final class DanmakuMenuSession {
    private(set) var target:DanmakuActionTarget?
    private(set) var vote:DanmakuVote?
    private(set) var reported = false
    private(set) var senderBlocked = false
    private(set) var writing = false
    private(set) var reading = false
    private(set) var status = ""
    private(set) var problem = ""
    @ObservationIgnored private var task:Task<Void,Never>?

    func close() {
        task?.cancel()
        task = nil
        target = nil
        vote = nil
        writing = false
        reading = false
        reported = false
        senderBlocked = false
        status = ""
        problem = ""
    }
    func open(_ selection:BulletSelection,engine:Transport) {
        close()
        guard let target = engine.danmakuTarget(selection) else { return }
        self.target = target
        let prior = engine.danmakuStatus(target)
        vote = prior.vote
        reported = prior.reported
        reading = true
        task = Task { [weak self,weak engine,weak selection] in
            guard let self,let engine,let selection,!Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.reading = false } }
            guard self.target == target,engine.danmakuTarget(selection) == target else { return }
            do {
                let result = try await Service.shared.danmakuAction(.stats,for:target)
                guard !Task.isCancelled,self.target == target,
                      engine.applyDanmaku(result,to:selection,target:target) else { return }
                self.vote = engine.danmakuStatus(target).vote
            } catch {
                guard !Task.isCancelled,self.target == target,engine.danmakuTarget(selection) == target else { return }
                // The stats endpoint is optional. A failed read never toggles a vote.
                self.status = self.vote == nil ? "暂时无法读取点赞状态，仍可点赞。" : "暂时显示上次确认的点赞状态。"
            }
        }
    }

    func submit(_ action:DanmakuAction,alsoBlock:Bool,selection:BulletSelection,engine:Transport) {
        guard !writing,let target,engine.danmakuTarget(selection) == target else { return }
        switch action {
        case .report:
            guard !target.mine,!reported,!engine.danmakuStatus(target).reported else { return }
        case .like(let requested):
            guard !alsoBlock,requested != (vote?.liked ?? false) else { return }
        case .recall:
            guard !alsoBlock,target.mine else { return }
        case .stats,.blockSender: return
        }
        guard !alsoBlock || (target.senderRule != nil && !senderBlocked) else { return }
        task?.cancel()
        reading = false
        writing = true
        status = ""
        problem = ""
        task = Task { [weak self,weak engine,weak selection] in
            guard let self,let engine,let selection,!Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.writing = false } }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.target == target && engine.danmakuTarget(selection) == target
            }
            guard current() else { return }
            var maySyncBlock = true
            do {
                let result = try await Service.shared.danmakuAction(action,for:target)
                guard current(),engine.applyDanmaku(result,to:selection,target:target) else { return }
                switch result {
                case .liked(let value),.existingLike(let value):
                    self.vote = engine.danmakuStatus(target).vote
                    self.status = value ? "已点赞" : "已取消点赞"
                case .reported:
                    self.reported = true
                    self.status = "举报已提交"
                case .recalled,.stats,.blocked: return
                }
            } catch is CancellationError {
                if current() { self.problem = "登录状态已变化，请重新打开弹幕详情。" }
                return
            } catch {
                guard current() else { return }
                maySyncBlock = DanmakuAction.permitsFollowUp(after:error)
                self.problem = "操作未确认，\(error.localizedDescription)"
            }
            // Explicitly requested as an independent operation. Do not replay
            // the report when the sender rule could only be saved locally.
            guard current(),alsoBlock,let rule = target.senderRule else { return }
            let defaults = UserDefaults.standard
            let old = defaults.string(forKey:"dmWords") ?? ""
            let next = DanmakuRules.append(old,rule:rule)
            if old != next { defaults.set(next,forKey:"dmWords") }
            let local = old == next ? "本机已屏蔽该发送者" : "已在本机屏蔽该发送者"
            self.status = [self.status,local].filter { !$0.isEmpty }.joined(separator:"。")
            guard maySyncBlock else {
                self.status += "，未向云端提交屏蔽"
                return
            }
            do {
                _ = try await Service.shared.danmakuAction(.blockSender,for:target)
                guard current() else { return }
                self.senderBlocked = true
                self.status += "，已同步到云端"
            } catch {
                guard current() else { return }
                let failure = "云端屏蔽未确认，\(error.localizedDescription)"
                self.problem = [self.problem,failure].filter { !$0.isEmpty }.joined(separator:"\n")
            }
        }
    }
}

struct DanmakuActionRows:View {
    let session:DanmakuMenuSession
    let engine:Transport
    let selection:BulletSelection
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var reason = 0
    @State private var explanation = ""
    @State private var block = false
    @State private var proposal:Proposal?
    @State private var confirming = false
    private struct Proposal {
        let action:DanmakuAction
        let title:String
        let message:String
        let block:Bool
        let destructive:Bool
    }
    @State private var reportExpanded = false
    private var preview:String { DanmakuAction.preview(selection.row.rawText) }
    private func presentShortcut() {
        // Shortcuts open the existing form/confirmation once. They cannot
        // send a vote, recall or report on appearance or on a stats reply.
        guard let shortcut = selection.shortcut else { return }
        selection.shortcut = nil
        guard phase == .active,!session.writing,!confirming,let target = session.target,
              engine.danmakuTarget(selection) == target else { return }
        switch shortcut {
        case .like:
            guard let vote = session.vote,session.status.isEmpty,session.problem.isEmpty else { return }
            propose(.like(!vote.liked),vote.liked ? "取消点赞" : "点赞","弹幕「\(preview)」")
        case .recall:
            if target.mine {
                propose(.recall,"撤回","「\(preview)」\n仅可撤回自己在 2 分钟内发送的弹幕，每天最多 3 次。",destructive:true)
            }
        case .report:
            if !target.mine,!session.reported { reportExpanded = true }
        }
    }
    private func propose(_ action:DanmakuAction,_ title:String,_ message:String,
                         block:Bool = false,destructive:Bool = false) {
        proposal = Proposal(action:action,title:title,message:message,block:block,destructive:destructive)
        confirming = true
    }
    var body:some View {
        Section {
            if let target = session.target {
                let liked = session.vote?.liked ?? false
                let count = session.vote?.count ?? selection.row.targetLikes
                Button {
                    propose(.like(!liked),liked ? "取消点赞" : "点赞","弹幕「\(preview)」")
                } label: {
                    HStack {
                        Label(liked ? "取消点赞" : "点赞",systemImage:liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        Spacer()
                        if session.reading { ProgressView() }
                        Text(String(count)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }.disabled(session.reading)
                if target.mine {
                    Button(role:.destructive) {
                        propose(.recall,"撤回","「\(preview)」\n仅可撤回自己在 2 分钟内发送的弹幕，每天最多 3 次。",destructive:true)
                    } label: { Label("撤回这条弹幕",systemImage:"arrow.uturn.backward") }
                } else if session.reported {
                    Label("已举报这条弹幕",systemImage:"checkmark.circle")
                } else {
                    reportForm(target)
                }
                if session.writing { ProgressView("正在提交…") }
                if !session.status.isEmpty { Text(session.status).font(.footnote).foregroundStyle(.secondary) }
                if !session.problem.isEmpty { Text(session.problem).font(.footnote).foregroundStyle(.red) }
            } else {
                if selection.row.targetLikes > 0 { Label(String(selection.row.targetLikes),systemImage:"hand.thumbsup") }
                if engine.offline {
                    Text("离线播放时无法进行在线互动。").font(.footnote).foregroundStyle(.secondary)
                } else if library.account == nil {
                    Text("登录后可点赞、举报或撤回自己的弹幕。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("当前弹幕暂不支持在线互动。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("弹幕互动")
        } footer: {
            if selection.row.duplicateCount > 1 { Text("合并显示的弹幕只对点选的这一条操作。") }
        }
        .disabled(session.writing)
        .onChange(of:session.reading) { previous,current in
            if previous && !current { presentShortcut() }
        }
        .onChange(of:session.target) { _,target in
            if target != nil,selection.shortcut == .report { presentShortcut() }
        }
        .confirmationDialog("确认弹幕操作",isPresented:$confirming,titleVisibility:.visible,presenting:proposal) { pending in
            Button(pending.title,role:pending.destructive ? .destructive : nil) {
                guard phase == .active,engine.recognizesBullet(selection) else { return }
                session.submit(pending.action,alsoBlock:pending.block,selection:selection,engine:engine)
            }
            Button("取消",role:.cancel) {}
        } message: { pending in Text(pending.message) }
    }

    private func reportForm(_ target:DanmakuActionTarget) -> some View {
        DisclosureGroup("举报弹幕",isExpanded:$reportExpanded) {
            Picker("举报原因",selection:$reason) {
                Text("请选择").tag(0)
                ForEach(DanmakuReport.reasons.indices,id:\.self) { index in
                    let row = DanmakuReport.reasons[index]
                    Text(row.label).tag(row.id)
                }
            }
            if reason == 11 {
                TextField("请说明举报原因",text:$explanation,axis:.vertical).lineLimit(2...5)
            }
            if target.senderRule != nil,!session.senderBlocked {
                Toggle("同时在本机和云端屏蔽该发送者",isOn:$block)
            }
            let form = DanmakuReport(reason:reason,explanation:explanation)
            Button("提交举报",role:.destructive) {
                guard let form else { return }
                let details = form.explanation.isEmpty ? form.title : form.title + "，" + form.explanation
                let together = block && !session.senderBlocked
                let note = together ? "\n无论举报是否成功，都会另行在本机和云端屏蔽该发送者。" : ""
                propose(.report(form),"提交举报","「\(preview)」\n举报原因　\(details)" + note,block:together,destructive:true)
            }.disabled(form == nil)
        }
    }
}
