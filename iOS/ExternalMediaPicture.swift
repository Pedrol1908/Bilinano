// GPL-3.0 · ExternalMediaPlayerScreen.enterSystemPip and ExternalNativePlayerOverlay.
import AVKit
import SwiftUI

@MainActor final class ExternalMediaPicture:NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private let token:UUID
    private weak var engine:ExternalMediaEngine?
    private weak var layer:AVPlayerLayer?
    private weak var item:AVPlayerItem?
    private let controller:AVPictureInPictureController
    private var work:Task<Void,Never>?
    private var attached = true

    init?(engine:ExternalMediaEngine,layer:AVPlayerLayer,token:UUID) {
        guard let item = engine.player.currentItem,layer.player === engine.player,
              let controller = AVPictureInPictureController(playerLayer:layer) else { return nil }
        self.engine = engine
        self.layer = layer
        self.item = item
        self.token = token
        self.controller = controller
        super.init()
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.delegate = self
    }
    private var current:ExternalMediaEngine? {
        guard attached,let engine,let layer,let item,
              engine.pictureOwns(token,layer:layer,item:item) else { return nil }
        return engine
    }
    func start() {
        work = Task { @MainActor [weak self] in
            for _ in 0..<32 {
                guard let self,!Task.isCancelled else { return }
                guard let engine = self.current,UIApplication.shared.applicationState == .active,
                      !engine.player.isExternalPlaybackActive else { self.finished(); return }
                if self.layer?.isReadyForDisplay == true,self.controller.isPictureInPicturePossible {
                    guard engine.pictureSubmitted(self.token) else { self.finished(); return }
                    self.controller.startPictureInPicture()
                    do { try await Task.sleep(for:.seconds(4)) } catch { return }
                    if !Task.isCancelled { self.finished() }
                    return
                }
                do { try await Task.sleep(for:.milliseconds(65)) } catch { return }
            }
            self?.finished()
        }
    }
    func leave() {
        guard attached else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        else { finished() }
    }
    func discard() {
        guard attached else { return }
        attached = false
        work?.cancel()
        work = nil
        controller.delegate = nil
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
    }
    private func finished() {
        guard attached else { return }
        discard()
        engine?.pictureEnded(token)
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ sender:AVPictureInPictureController) {
        guard sender === controller,let engine = current,engine.pictureStarted(token) else { finished(); return }
        work?.cancel()
        work = nil
    }
    func pictureInPictureController(_ sender:AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error:Error) {
        if sender === controller { finished() }
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ sender:AVPictureInPictureController) {
        if sender === controller { finished() }
    }
    func pictureInPictureController(_ sender:AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:@escaping (Bool) -> Void) {
        guard sender === controller,let engine = current else { completionHandler(false); return }
        completionHandler(engine.pictureRestoring(token))
    }
}

// ExternalMediaPlayerScreen.toggleFullscreen owns a presentation, not a
// particular route. A source change therefore does not rotate the window
// again. iPad multitasking and system-denied requests keep a window layout.
@MainActor final class ExternalMediaOrientation {
    private var turn = ExternalPlaybackPolicy.Expansion()
    private weak var original:UIWindow?
    private weak var scene:UIWindowScene?
    func enter(_ window:UIWindow?,picture:ExternalPlaybackPolicy.Picture) {
        guard let window,let scene = window.windowScene,
              let token = turn.enter(phone:scene.traitCollection.userInterfaceIdiom == .phone,
                  portrait:scene.effectiveGeometry.interfaceOrientation == .portrait,
                  active:window.isKeyWindow && scene.activationState == .foregroundActive,
                  inline:picture == .inline) else { return }
        original = window
        self.scene = scene
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { [weak self] _ in
            self?.turn.rejected(token)
        }
    }
    func leave(_ window:UIWindow?) {
        defer { original = nil; scene = nil }
        let matches = original != nil && original?.windowScene === scene &&
            (window == nil || window === original)
        guard turn.leave(sameWindow:matches,active:scene?.activationState == .foregroundActive),
              let scene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait)) { _ in }
    }
}

@MainActor final class ExternalVideoHost:UIView {
    // Use a real player layer rather than a snapshot or a hidden second player.
    let video = AVPlayerLayer()
    weak var owner:ExternalMediaEngine?
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        video.videoGravity = .resizeAspect
        layer.addSublayer(video)
    }
    required init?(coder:NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }
    func bind(_ engine:ExternalMediaEngine) {
        if owner !== engine { owner?.detach(self); owner = engine }
        if video.player !== engine.player { video.player = engine.player }
        engine.attach(self)
    }
}

struct ExternalVideoSurface:UIViewRepresentable {
    let engine:ExternalMediaEngine
    let player:AVPlayer
    func makeUIView(context:Context) -> ExternalVideoHost {
        let host = ExternalVideoHost(frame:.zero)
        host.bind(engine)
        return host
    }
    func updateUIView(_ view:ExternalVideoHost,context:Context) {
        if player === engine.player { view.bind(engine) }
    }
    static func dismantleUIView(_ view:ExternalVideoHost,coordinator:()) {
        view.owner?.detach(view)
        view.video.player = nil
        view.owner = nil
    }
}
