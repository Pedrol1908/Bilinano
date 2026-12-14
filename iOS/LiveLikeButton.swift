// GPL-3.0 · LiveChatSection.LiveLikeButton and LivePlayerViewModel.clickLike.
import SwiftUI
import UIKit

// A real control leaves scrolling and accessibility activation to UIKit.
// Only a completed action contributes its held duration to the next batch.
private struct LiveHeart:UIViewRepresentable {
    let enabled:Bool
    let title:String
    let began:() -> Void
    let cancelled:() -> Void
    let activated:() -> Void
    func makeCoordinator() -> Events { Events(self) }
    func makeUIView(context:Context) -> UIButton {
        let button = UIButton(type:.system)
        button.accessibilityIdentifier = "live-room-like"
        button.accessibilityLabel = "点赞直播间"
        button.accessibilityHint = "轻点一次或长按连续点赞"
        button.addTarget(context.coordinator,action:#selector(Events.down),for:[.touchDown,.touchDragEnter])
        button.addTarget(context.coordinator,action:#selector(Events.cancel),for:[.touchCancel,.touchDragExit,.touchUpOutside])
        button.addTarget(context.coordinator,action:#selector(Events.commit),for:.primaryActionTriggered)
        return button
    }
    func updateUIView(_ view:UIButton,context:Context) {
        context.coordinator.owner = self
        view.isEnabled = enabled
        view.accessibilityValue = title.isEmpty ? nil : title
        view.setImage(title.isEmpty ? UIImage(systemName:"heart") : nil,for:.normal)
        view.setTitle(title,for:.normal)
        view.titleLabel?.font = .monospacedDigitSystemFont(ofSize:14,weight:.semibold)
        view.titleLabel?.adjustsFontSizeToFitWidth = true
    }
    @MainActor final class Events:NSObject {
        var owner:LiveHeart
        init(_ owner:LiveHeart) { self.owner = owner }
        @objc func down() { owner.began() }
        @objc func cancel() { owner.cancelled() }
        @objc func commit() { owner.activated() }
    }
}

struct LiveLikeButton:View {
    let target:LiveLikeTarget
    @Binding var message:String?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scene
    @State private var start:TimeInterval?
    @State private var pending = 0
    @State private var sending = false
    @State private var revision = UUID()
    @State private var sent = false
    private var valid:Bool {
        scene == .active && target.room > 0 && target.scope.primary > 0 &&
            target.scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private var held:Int {
        start.map { LiveLikeTarget.count(held:ProcessInfo.processInfo.systemUptime-$0) } ?? 0
    }
    var body:some View {
        TimelineView(.animation(minimumInterval:0.08,paused:start == nil)) { _ in
            let value = pending + held
            LiveHeart(enabled:!sending && target.room > 0,title:value > 0 ? "+\(value)" : sent ? "已赞" : "",began:{
                guard valid,!sending else { return }
                revision = UUID()
                sent = false
                start = ProcessInfo.processInfo.systemUptime
            },cancelled:{
                start = nil
                revision = UUID()
            },activated:{
                guard library.account != nil else { library.showLogin = true; return }
                guard valid,!sending else { start = nil; return }
                pending = min(Int(Int32.max),pending + max(1,held))
                start = nil; sent = false; revision = UUID()
            })
        }
        .frame(width:44,height:44)
        .task(id:revision) {
            let expected = revision
            guard valid,pending > 0,start == nil,!sending else { return }
            do { try await Task.sleep(for:.milliseconds(LiveLikeTarget.mergeDelay)) } catch { return }
            guard expected == revision,valid,start == nil,pending > 0,!Task.isCancelled else { return }
            let count = pending
            pending = 0; sending = true; message = nil
            defer { sending = false }
            do {
                try await Service.shared.likeRoom(target,count:count)
                guard !Task.isCancelled,valid,revision == expected else { return }
                sent = true
            } catch {
                if !Task.isCancelled,valid,revision == expected { message = "点赞失败，" + error.localizedDescription }
            }
        }
        .onChange(of:scene) { if scene != .active { reset() } }
        .onDisappear { reset() }
    }
    private func reset() {
        start = nil; pending = 0; sent = false; revision = UUID()
    }
}
