// GPL-3.0 · 711 PluginEffectHintBus and PluginEffectHintPolicy.
import SwiftUI

// Place only on a committed video timeline. Queries, exports, cancelled
// projections and live comments must not consume the group cooldown.
@MainActor struct DanmakuFilterHint:View {
    let name:String
    let revision:UUID
    @AppStorage(DanmakuPluginPolicy.hintKey) private var enabled = false
    @Environment(\.scenePhase) private var phase
    @State private var shown:UUID?
    private static var previous:TimeInterval?

    var body:some View {
        ZStack {
            if enabled,phase == .active,shown == revision {
                HStack(spacing:6) {
                    Image(systemName:"line.3.horizontal.decrease.circle.fill")
                    VStack(alignment:.leading,spacing:1) {
                        Text(verbatim:name + "已生效").font(.caption.bold()).lineLimit(1)
                        Text("已屏蔽干扰弹幕").font(.caption2)
                    }
                }
                .padding(.horizontal,12).padding(.vertical,7)
                .foregroundStyle(.white).background(.black.opacity(0.72),in:.rect(cornerRadius:12))
                .frame(maxWidth:230)
            }
        }
        .allowsHitTesting(false)
        .task(id:revision) {
            guard enabled,phase == .active,!Task.isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard DanmakuPluginPolicy.canHint(previous:Self.previous,now:now) else { return }
            Self.previous = now
            shown = revision
            do { try await Task.sleep(for:.milliseconds(2400)) } catch { return }
            if shown == revision { shown = nil }
        }
        .onChange(of:enabled) { if !enabled { shown = nil } }
        .onChange(of:phase) { if phase != .active { shown = nil } }
    }
}
