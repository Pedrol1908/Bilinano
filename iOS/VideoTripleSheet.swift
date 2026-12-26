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
    @Binding var charging:Bool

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
        view.addTarget(context.coordinator,action:#selector(Events.activate),for:.primaryActionTriggered)
        let hold = UILongPressGestureRecognizer(target:context.coordinator,action:#selector(Events.hold(_:)))
        // Separate recognition from the 900 ms hold. Cancelling after the
        // gesture wins cannot fall back to a short like.
        hold.minimumPressDuration = 0.28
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
        if !enabled { context.coordinator.invalidate() }
    }
    static func dismantleUIView(_ view:UIButton,coordinator:Events) {
        coordinator.invalidate()
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:UIButton,context:Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by:CGSize(width:44,height:54))
    }
    @MainActor final class Events:NSObject {
        var owner:VideoLikeControl
        private var timer:Task<Void,Never>?
        private var stamp = UUID()
        private var pressing = false
        private let impact = UIImpactFeedbackGenerator(style:.medium)
        private let light = UIImpactFeedbackGenerator(style:.light)
        private let tick = UISelectionFeedbackGenerator()
        private var haptics:Bool {
            UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false
        }
        init(_ owner:VideoLikeControl) {
            self.owner = owner
            super.init()
            NotificationCenter.default.addObserver(self,selector:#selector(interrupt),
                name:UIApplication.willResignActiveNotification,object:nil)
        }
        func invalidate() {
            stamp = UUID()
            timer?.cancel()
            timer = nil
            guard pressing else { return }
            pressing = false
            let tag = stamp
            // Dismantling and disabling are synchronous view updates.
            Task { @MainActor [self] in
                if stamp == tag && !pressing { owner.charging = false }
            }
        }
        @objc private func interrupt() { invalidate() }
        @objc func activate() {
            guard !pressing,owner.enabled,UIApplication.shared.applicationState == .active else { return }
            if haptics { light.impactOccurred() }
            owner.tap()
        }
        @objc func accessibleHold() -> Bool {
            guard !pressing,owner.enabled,UIApplication.shared.applicationState == .active else { return false }
            owner.triple()
            return true
        }
        private func permitted(_ gesture:UILongPressGestureRecognizer,tag:UUID) -> Bool {
            guard tag == stamp,pressing,owner.enabled,let button = gesture.view as? UIButton,
                  button.window?.windowScene?.activationState == .foregroundActive,
                  gesture.state == .began || gesture.state == .changed else { return false }
            return button.bounds.insetBy(dx:-10,dy:-10).contains(gesture.location(in:button))
        }
        @objc func hold(_ gesture:UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard owner.enabled,!pressing else { return }
                (gesture.view as? UIButton)?.cancelTracking(with:nil)
                stamp = UUID()
                pressing = true
                owner.charging = true
                let tag = stamp
                let start = CACurrentMediaTime()
                timer = Task { [weak self,weak gesture] in
                    guard let self,let gesture else { return }
                    var cadence = VideoTripleHoldPolicy()
                    // Schedule seven deadlines, never a permanent frame timer.
                    for mark in VideoTripleHoldPolicy.marks + [1.0] {
                        let deadline = start + mark * VideoTripleHoldPolicy.hold
                        while CACurrentMediaTime() < deadline {
                            do { try await Task.sleep(for:.seconds(max(0,deadline-CACurrentMediaTime()))) }
                            catch { return }
                        }
                        guard !Task.isCancelled,stamp == tag else { return }
                        guard permitted(gesture,tag:tag) else { invalidate(); return }
                        let elapsed = (CACurrentMediaTime()-start)/VideoTripleHoldPolicy.hold
                        let progress = max(mark,min(elapsed,mark < 1 ? 0.999 : 1))
                        guard let cue = cadence.sample(progress) else { continue }
                        if cue == .completed {
                            pressing = false
                            owner.charging = false
                            if haptics { impact.impactOccurred(intensity:1) }
                            owner.triple()
                            do { try await Task.sleep(for:.seconds(VideoTripleHoldPolicy.secondPulse)) }
                            catch { return }
                            if stamp == tag,haptics,UIApplication.shared.applicationState == .active { tick.selectionChanged() }
                            return
                        }
                        if haptics {
                            let value = CGFloat(VideoTripleHoldPolicy.intensity(progress))
                            switch cue {
                            case .low: light.impactOccurred(intensity:value)
                            case .medium: impact.impactOccurred(intensity:value * 0.85)
                            case .high: impact.impactOccurred(intensity:value)
                            case .completed: break
                            }
                        }
                    }
                }
            case .changed:
                if pressing && !permitted(gesture,tag:stamp) { invalidate() }
            default:
                if pressing { invalidate() }
            }
        }
    }
}

struct VideoChargeRing:View {
    let active:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        Circle()
            .trim(from:0,to:active ? 1 : 0)
            .stroke(Color.accentColor,style:StrokeStyle(lineWidth:2.2,lineCap:.round))
            .rotationEffect(.degrees(-90))
            .animation(reduceMotion ? nil : (active ? .linear(duration:VideoTripleHoldPolicy.hold)
                : .easeOut(duration:VideoTripleHoldPolicy.reverse)),value:active)
            .accessibilityHidden(true).allowsHitTesting(false)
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
