// GPL-3.0 · PortraitVideoPager.onToggleFullscreen, PlayerOrientationPolicy.
import SwiftUI
import UIKit

extension PortraitPageOwner {
    var landscapeOwner:ShortMenuPolicy.Landscape {
        .init(scope:scope,visit:visit,loan:loan,generation:generation,slot:slot,key:key,cid:cid)
    }
}

// Unlike the ordinary detail screen, the pager owns its playback surface
// throughout this transition. Never return a loan, reload, seek or record
// an extra progress event just to change the size of its window.
@MainActor @Observable final class ShortLandscape {
    private(set) var owner:ShortMenuPolicy.Landscape?
    private(set) var request:UUID?
    private(set) var waiting = false
    @ObservationIgnored fileprivate weak var probe:UIView?
    @ObservationIgnored private weak var originalScene:UIWindowScene?
    @ObservationIgnored private var restore:UIInterfaceOrientationMask?
    var expanded:Bool { owner != nil }

    func enter(_ page:PortraitPageOwner) {
        guard !expanded,let scene = probe?.window?.windowScene,scene.activationState == .foregroundActive else { return }
        owner = page.landscapeOwner
        let ticket = UUID()
        request = ticket
        let before = scene.effectiveGeometry.interfaceOrientation
        // Keep a narrow iPad window local to its own scene. It may be next
        // to an unrelated app that should not rotate with this video.
        guard scene.traitCollection.userInterfaceIdiom == .phone,before.isPortrait else { return }
        originalScene = scene
        restore = before == .portraitUpsideDown ? .portraitUpsideDown : .portrait
        waiting = true
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { [weak self] _ in
            guard let self,self.request == ticket else { return }
            self.waiting = false
            self.restore = nil
            self.originalScene = nil
        }
    }
    fileprivate func allowFallback(_ ticket:UUID?) async {
        guard let ticket,ticket == request,waiting else { return }
        // Geometry requests have a failure callback but no success callback.
        // Allow UIKit to finish first. A wide viewport never rotates twice.
        do { try await Task.sleep(for:.milliseconds(700)) } catch { return }
        guard !Task.isCancelled,request == ticket else { return }
        waiting = false
    }
    func exit() {
        guard expanded else { return }
        owner = nil
        request = nil
        waiting = false
        defer { originalScene = nil; restore = nil }
        guard let scene = originalScene,let restore,scene.activationState == .foregroundActive,
              probe?.window?.windowScene == nil || probe?.window?.windowScene === scene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:restore)) { _ in }
    }
}

private struct ShortLandscapeWindow:UIViewRepresentable {
    let mode:ShortLandscape
    func makeUIView(context:Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        mode.probe = view
        return view
    }
    func updateUIView(_ view:UIView,context:Context) { mode.probe = view }
}

// Both orientations share exactly one scroll reader and NativePlayer.
// Transform the controls with the video when the system denies rotation.
struct ShortLandscapeLayout:ViewModifier {
    let mode:ShortLandscape
    func body(content:Content) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let turn = ShortMenuPolicy.Landscape.rotateLocally(expanded:mode.expanded,waiting:mode.waiting,
                width:Double(size.width),height:Double(size.height))
            content
                .frame(width:turn ? size.height : size.width,height:turn ? size.width : size.height)
                .rotationEffect(.degrees(turn ? 90 : 0))
                .position(x:size.width / 2,y:size.height / 2)
        }
        .background { ShortLandscapeWindow(mode:mode).allowsHitTesting(false) }
        .task(id:mode.request) { [ticket = mode.request] in await mode.allowFallback(ticket) }
    }
}
