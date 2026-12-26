// GPL-3.0 · VideoActionSection, TripleActionMotionSpec and VideoEngagementViewModel.
import SwiftUI

import UIKit

// A native button owns taps, keyboard and VoiceOver activation. A recognized
// hold cancels that touch before the button can emit its primary action.
struct VideoLikeControl:UIViewRepresentable {
    let enabled:Bool
    let selected:Bool
    let count:String
    let tap:() -> Void
    let triple:() -> Void
    static let holdSeconds:TimeInterval = 0.9

    func makeCoordinator() -> Events { Events(self) }
    func makeUIView(context:Context) -> UIButton {
        let view = UIButton(type:.custom)
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "pai-action-like"
        view.accessibilityLabel = "点赞"
        view.accessibilityHint = "长按一键三连，确认后才会投币"
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name:"一键三连",target:context.coordinator,selector:#selector(Events.accessibleHold))
        ]
        view.addTarget(context.coordinator,action:#selector(Events.begin(_:)),for:.touchDown)
        view.addTarget(context.coordinator,action:#selector(Events.cancel),for:[.touchCancel,.touchUpOutside,.touchDragExit])
        view.addTarget(context.coordinator,action:#selector(Events.activate),for:.primaryActionTriggered)
        let hold = UILongPressGestureRecognizer(target:context.coordinator,action:#selector(Events.hold(_:)))
        hold.minimumPressDuration = Self.holdSeconds
        hold.allowableMovement = 20
        hold.cancelsTouchesInView = true
        view.addGestureRecognizer(hold)
        return view
    }
    func updateUIView(_ view:UIButton,context:Context) {
        context.coordinator.owner = self
        view.isEnabled = enabled
        view.isSelected = selected
        view.accessibilityValue = count
        if !enabled { context.coordinator.cancel() }
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:UIButton,context:Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by:CGSize(width:44,height:54))
    }
    @MainActor final class Events:NSObject {
        var owner:VideoLikeControl
        private let ring = CAShapeLayer()
        init(_ owner:VideoLikeControl) { self.owner = owner }
        @objc func begin(_ button:UIButton) {
            cancel()
            guard owner.enabled,!UIAccessibility.isReduceMotionEnabled else { return }
            let center = CGPoint(x:button.bounds.midX,y:button.bounds.minY+15)
            ring.path = UIBezierPath(arcCenter:center,radius:15,startAngle:-CGFloat.pi/2,
                                     endAngle:1.5 * CGFloat.pi,clockwise:true).cgPath
            ring.fillColor = UIColor.clear.cgColor
            ring.strokeColor = button.tintColor.cgColor
            ring.lineWidth = 2
            ring.lineCap = .round
            button.layer.addSublayer(ring)
            let draw = CABasicAnimation(keyPath:"strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = VideoLikeControl.holdSeconds
            ring.add(draw,forKey:"hold")
        }
        @objc func cancel() { ring.removeAllAnimations(); ring.removeFromSuperlayer() }
        @objc func activate() {
            cancel()
            if owner.enabled { owner.tap() }
        }
        @objc func accessibleHold() -> Bool {
            guard owner.enabled else { return false }
            owner.triple()
            return true
        }
        @objc func hold(_ sender:UILongPressGestureRecognizer) {
            cancel()
            guard sender.state == .began,owner.enabled else { return }
            (sender.view as? UIButton)?.cancelTracking(with:nil)
            owner.triple()
        }
    }
}

struct VideoTripleSheet:View {
    let target:ActionTarget
    let engine:Transport
    let totals:VideoActionStats?
    var permitsAction:()->Bool = { true }
    let didFinish:(VideoResponseState,Bool)->Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var progress:TripleProgress?
    @State private var error:String?
    @State private var sending = false
    @State private var confirmed = false
    @State private var finished = false
    @State private var requestID = 0
    @State private var startedID = 0
    @State private var prepareID = 0
    private var active:String? {
        guard permitsAction(),engine.ready,!engine.offline,!engine.live,
              target.matches(engine.source,owner:library.account?.id,session:library.historyScope.session)
        else { return nil }
        return target.id
    }
    private func label(_ index:Int,progress:TripleProgress) -> String {
        if progress.outcomes.indices.contains(index) {
            switch progress.outcomes[index] {
            case .confirmed: return "已完成"
            case .rejected: return "未成功"
            case .uncertain: return "待确认"
            case .blocked: return "操作受限"
            }
        }
        if progress.pending == progress.plan.steps[index] { return "提交中" }
        return finished && !sending ? "未执行" : "待执行"
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.video.title).lineLimit(3)
                    if let progress {
                        ForEach(progress.plan.steps.indices,id:\.self) { index in
                            LabeledContent(progress.plan.steps[index].title,value:label(index,progress:progress))
                        }
                        if let name = progress.plan.folderName { LabeledContent("默认收藏夹",value:name) }
                        if progress.complete {
                            Label(progress.plan.steps.isEmpty ? "已完成三连，无需重复操作" : "三连完成",
                                  systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                        } else if !finished {
                            Button(progress.plan.cost > 0 ? "确认三连 · 消耗 \(progress.plan.cost) 枚硬币" : "补齐三连 · 无需投币") {
                                confirmed = true
                            }.disabled(sending || active == nil)
                        }
                    } else if error == nil { ProgressView("正在核对互动状态") }
                } footer: {
                    Text("已完成的操作会跳过。投币无法撤回。各项分开提交，部分失败时已完成的操作仍会保留。")
                }
                if active == nil { Text("视频或账号已更换，操作已停止。") }
                if let error {
                    Text(error).foregroundStyle(.red)
                    if !finished && !sending && active != nil {
                        Button("重新核对状态") { prepareID += 1 }
                    }
                }
            }
            .navigationTitle("一键三连").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(finished && !sending ? "完成" : "关闭") { close() }.disabled(sending) }
            .confirmationDialog("确认操作「\(target.video.title)」？",isPresented:$confirmed,titleVisibility:.visible) {
                if let plan = progress?.plan {
                    Button(plan.cost == 0 ? "确认补齐" : "确认消耗 \(plan.cost) 枚硬币") {
                        guard !sending,!finished,active != nil else { return }
                        sending = true
                        requestID += 1
                    }
                }
            }
            .task(id:prepareID) { await prepare() }
            .task(id:requestID) {
                guard sending, requestID > startedID else { return }
                startedID = requestID
                await submit()
            }
        }
        .presentationDetents([.medium,.large])
        .interactiveDismissDisabled(sending)
    }

    private func snapshot() async throws -> TripleProgress {
        guard active != nil,!Task.isCancelled else { throw CancellationError() }
        var relation = try await Service.shared.playerRelation(target)
        guard active != nil,!Task.isCancelled else { throw CancellationError() }
        if let totals { relation.stats = totals }
        var folders:VideoFolders?
        if relation.favorite == false {
            folders = try await Service.shared.videoFolders(target)
            guard active != nil,!Task.isCancelled else { throw CancellationError() }
        }
        return try TripleProgress(relation,folders:folders)
    }
    private func prepare() async {
        error = nil
        progress = nil
        do {
            let next = try await snapshot()
            guard active != nil,!Task.isCancelled else { return }
            progress = next
            if next.complete { didFinish(next.state,false) }
        } catch {
            if !Task.isCancelled { self.error = "无法核对互动状态或默认收藏夹，请稍后重试。" }
        }
    }

    private func submit() async {
        defer { sending = false }
        guard let approved = progress?.plan,active != nil,!finished else { return }
        var current:TripleProgress
        do { current = try await snapshot() }
        catch {
            if !Task.isCancelled { self.error = "未提交，无法核对最新互动状态。"; progress = nil }
            return
        }
        guard active != nil,!Task.isCancelled else { return }
        guard current.plan == approved else {
            progress = nil
            error = "状态或默认收藏夹已改变，请重新核对后确认。"
            return
        }
        // From here this confirmation is spent, even if the scene disappears
        // while the server is processing a charge.
        finished = true
        while !Task.isCancelled, let step = current.take(current:active) {
            progress = current
            var outcome = TripleProgress.Result.confirmed
            do { try await Service.shared.perform(step,for:target) }
            catch let issue as Failure where issue.code != 0 {
                if [-101,-352,-403,-412,34004,401,403,412,429].contains(issue.code) { outcome = .blocked }
                else if (400...599).contains(issue.code) { outcome = .uncertain }
                else { outcome = .rejected }
            } catch { outcome = .uncertain }
            guard active != nil,!Task.isCancelled else { return }
            current.finish(step,as:outcome,current:active)
            progress = current
        }
        guard active != nil,!Task.isCancelled else { return }
        if !current.complete {
            if current.outcomes.last == .blocked { error = "账号或操作受限，已停止后续操作。" }
            else { error = current.stopped ? "无法确认操作结果。请检查实际状态，避免重复投币。" : "部分操作未完成，请核对各项结果。" }
        }
        didFinish(current.state,!current.complete)
    }
}
