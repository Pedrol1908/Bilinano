// GPL-3.0 · HotDanmakuBar and AnimatedCountText.
import SwiftUI
import Observation

// Canvas owns the glyph measurements. Transfer only the visible counter
// positions and confirmed targets, never a user action or an unfiltered row.
final class HotDanmakuCountBoard:@unchecked Sendable {
    struct Frame:Equatable,Sendable {
        let revision:UUID
        let size:CGSize
        let labels:[HotDanmakuPolicy.Counter]
    }
    @MainActor @Observable final class Display {
        var frame:Frame?
    }
    @MainActor lazy var display = Display()
    private let lock = NSLock()
    private var order = DanmakuRenderPolicy.FrameOrder()
    private var pending:Frame?
    private var ticket:UInt = 0

    func publish(_ frame:Frame,issued:UInt64) {
        let key:UInt? = lock.withLock {
            guard order.accept(issued),pending != frame else { return nil }
            pending = frame
            ticket &+= 1
            return ticket
        }
        guard let key else { return }
        Task { @MainActor [weak self] in
            guard let self,self.lock.withLock({ self.ticket == key }) else { return }
            self.display.frame = frame
        }
    }
    @MainActor func clear() {
        lock.withLock {
            _ = order.accept(DispatchTime.now().uptimeNanoseconds)
            pending = nil
            ticket &+= 1
        }
        display.frame = nil
    }
}

struct HotDanmakuCountView:View {
    let board:HotDanmakuCountBoard
    let revision:UUID
    var body:some View {
        GeometryReader { geometry in
            if let frame = board.display.frame,frame.revision == revision,frame.size == geometry.size {
                ForEach(frame.labels) { label in
                    Number(label:label)
                        .frame(width:label.width,height:30,alignment:.leading)
                        .clipped()
                        .position(x:label.left+label.width/2,y:label.centerY)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private struct Number:View {
        typealias Motion = HotDanmakuPolicy.CountMotion
        let label:HotDanmakuPolicy.Counter
        @State private var motion:Motion?
        @State private var running = false
        var body:some View {
            // A short, local animation still runs after a vote while AVPlayer
            // is paused. It never wakes the player's own CADisplayLink.
            TimelineView(.animation(minimumInterval:1.0/60.0,paused:!running)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let pose = motion?.pose(running ? now : .infinity) ?? Motion.Pose(count:0)
                Text(verbatim:"×"+String(pose.count))
                    .font(.system(size:19,weight:.bold).italic().monospacedDigit())
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal,1)
                    .scaleEffect(pose.scale,anchor:.leading)
                    .blur(radius:pose.blur)
                    .shadow(color:.black.opacity(0.9),radius:2,x:1,y:1)
            }
            .task(id:label.target) {
                guard !Task.isCancelled else { return }
                let change = Motion(target:label.target,now:ProcessInfo.processInfo.systemUptime,previous:motion)
                motion = change
                running = true
                do { try await Task.sleep(for:.seconds(change.lifetime)) } catch { return }
                guard !Task.isCancelled,motion == change else { return }
                running = false
            }
        }
    }
}
