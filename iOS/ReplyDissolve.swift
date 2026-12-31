// GPL-3.0 · BiliPai 704 ParticleDissolveEffect, VideoContentSection,
// TabletVideoLayout and SubReplyDetailComponents.
import SwiftUI

// Only the task retained by the confirmation action awaits this clock.
// Removing a row cancels the visual delay, never the write itself.
@MainActor @Observable final class ReplyDissolve {
    typealias Policy = VideoCommentPolicy.Dissolve
    let id = UUID()
    let reply:String
    private(set) var state = Policy()
    @ObservationIgnored private var timer:Task<Void,Never>?

    init(reply:String) { self.reply = reply }
    func attach(visible:Bool) {
        guard state.stage == .waiting else { return }
        state.attach(visible:visible)
        timer?.cancel()
    }
    func skip() {
        state.skip()
        timer?.cancel()
    }
    private func pause(_ seconds:Double) async {
        let delay = Task<Void,Never> { try? await Task.sleep(for:.seconds(seconds)) }
        timer = delay
        await delay.value
        timer = nil
    }
    func waitForRow() async -> Bool {
        // The selected row could have left the lazy list between opening the
        // confirmation dialog and tapping delete. Never wait for a GPU callback.
        if state.stage == .waiting { await pause(0.5) }
        if state.stage == .waiting { skip() }
        if state.stage == .attached {
            withAnimation(.linear(duration:Policy.duration)) { state.start() }
            await pause(Policy.duration)
        }
        if state.stage == .particles {
            withAnimation(.smooth(duration:Policy.collapse)) { state.collapseRow() }
            await pause(Policy.collapse)
        }
        return state.dispatch()
    }
}

private struct ReplyParticles:ViewModifier,Animatable {
    var progress:Double
    let spacing:Double
    let enabled:Bool
    var animatableData:Double {
        get { progress }
        set { progress = newValue }
    }
    func body(content:Content) -> some View {
        content.layerEffect(
            ShaderLibrary.biliReplyDissolve(.boundingRect,.float(Float(progress)),.float(Float(spacing))),
            maxSampleOffset:CGSize(width:72,height:104),isEnabled:enabled)
    }
}

// Keep one stable content tree for menus, loaded thumbnails and preview
// preferences. Only the selected row renders to a temporary SwiftUI layer.
struct ReplyDissolveRow:ViewModifier {
    let owned:Bool
    let run:ReplyDissolve?
    @Environment(\.displayScale) private var scale
    @State private var visible = false
    @State private var spacing:Double?
    func body(content:Content) -> some View {
        if owned { tracked(content) } else { content }
    }
    private func tracked(_ content:Content) -> some View {
        let phase = run?.state.stage
        let drawing = phase == .particles
        let collapsed = phase == .collapse
        let density = Double(scale)
        return content
            .modifier(ReplyParticles(progress:drawing || collapsed ? 1 : 0,
                                     spacing:spacing ?? 1,enabled:(drawing || collapsed) && spacing != nil))
            .opacity(collapsed ? 0 : 1)
            .frame(height:collapsed ? 0 : nil,alignment:.top)
            .allowsHitTesting(run == nil)
            .accessibilityHidden(drawing || collapsed)
            .onGeometryChange(for:Double?.self) { proxy in
                VideoCommentPolicy.Dissolve.cell(width:Double(proxy.size.width),
                                                 height:Double(proxy.size.height),scale:density)
            } action: { value in
                spacing = value
                if value == nil && drawing { run?.skip() }
            }
            .onScrollVisibilityChange(threshold:0.001) { shown in
                visible = shown
                if !shown && !collapsed { run?.skip() }
            }
            .onChange(of:run?.id,initial:true) { _,_ in run?.attach(visible:visible && spacing != nil) }
            .onDisappear { run?.skip() }
    }
}
