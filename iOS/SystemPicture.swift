// GPL-3.0 · VideoDetailScreen, MiniPlayerManager and PlayerPipEntryAction.
// AVPlayerViewController provides automatic PiP. Its public API does not
// expose an imperative start, so an explicit button uses a visible AVPlayerLayer.
import AVKit
import UIKit

@MainActor private final class PictureOutput:UIView {
    override class var layerClass:AnyClass { AVPlayerLayer.self }
    var video:AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor final class SystemPicture:NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private weak var engine:Transport?
    private weak var host:AVPlayerViewController?
    private let launch:PictureLaunch
    private weak var videoItem:AVPlayerItem?
    private let output:PictureOutput
    private let controller:AVPictureInPictureController
    private var pending:Task<Void,Never>?
    private var claim:UUID?
    private var began = false
    private var attached = false

    init?(engine:Transport,host:AVPlayerViewController) {
        guard let launch = engine.pictureLaunch,let item = engine.player.currentItem,
              let container = host.contentOverlayView,host.viewIfLoaded?.window != nil,
              container.bounds.width > 0,container.bounds.height > 0 else { return nil }
        let output = PictureOutput(frame:container.bounds)
        output.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        output.isUserInteractionEnabled = false
        output.isAccessibilityElement = false
        output.video.videoGravity = .resizeAspect
        output.video.player = engine.player
        guard let control = AVPictureInPictureController(playerLayer:output.video) else { return nil }
        self.engine = engine
        self.launch = launch
        self.videoItem = item
        self.host = host
        self.output = output
        controller = control
        super.init()
        controller.delegate = self
        host.allowsPictureInPicturePlayback = false
        container.insertSubview(output,at:0)
        attached = true
    }

    func start() {
        pending = Task { @MainActor [weak self] in
            for _ in 0..<32 {
                guard let self,!Task.isCancelled,self.attached,!self.began,
                      let host = self.host,let engine = self.engine,engine.ownsDisplay(host),
                      host.player === self.output.video.player,host.player === engine.player,
                      self.output.window != nil else { self?.failed(); return }
                guard self.videoItem != nil,self.videoItem === engine.player.currentItem else {
                    self.superseded()
                    return
                }
                switch engine.pictureStep(self.launch,rendered:self.output.video.isReadyForDisplay,
                                          possible:self.controller.isPictureInPicturePossible) {
                case .discard: self.superseded(); return
                case .wait: break
                case .start:
                    self.controller.startPictureInPicture()
                    do { try await Task.sleep(for:.seconds(4)) } catch { return }
                    if !self.began { self.failed() }
                    return
                }
                do { try await Task.sleep(for:.milliseconds(65)) } catch { return }
            }
            self?.failed()
        }
    }
    func discard() {
        guard attached else { return }
        attached = false
        pending?.cancel()
        pending = nil
        controller.delegate = nil
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        output.video.player = nil
        output.removeFromSuperview()
        if let host,engine?.ownsDisplay(host) == true { host.allowsPictureInPicturePlayback = true }
    }
    private func superseded() {
        guard attached,!began else { return }
        engine?.cancelPictureRequest(self,failed:false)
    }
    private func failed() {
        guard attached,!began else { return }
        guard engine?.pictureLaunch == launch,videoItem != nil,
              engine?.player.currentItem === videoItem else { superseded(); return }
        if let host,let claim { engine?.pictureEvent(.failed,host,claim:claim,driver:self) }
        else { engine?.cancelPictureRequest(self,failed:true) }
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ controller:AVPictureInPictureController) {
        guard controller === self.controller,attached,!began,claim == nil else { return }
        guard let host,let delegate = host.delegate as? NativePlayer.Coordinator,
              let engine,engine.ownsDisplay(host) else { failed(); return }
        guard videoItem != nil,engine.player.currentItem === videoItem,
              engine.pictureLaunch == launch else { superseded(); return }
        claim = engine.beginPicture(host,delegate:delegate,driver:self)
        if claim == nil { failed() }
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller:AVPictureInPictureController) {
        guard controller === self.controller,attached,!began else { return }
        guard let host,let claim,let engine,videoItem != nil,engine.player.currentItem === videoItem,
              engine.pictureLaunch == launch else { superseded(); return }
        engine.pictureEvent(.started,host,claim:claim,driver:self)
        guard attached,engine.inPictureInPicture,!engine.requestingPicture else { superseded(); return }
        began = true
        pending?.cancel()
        pending = nil
    }
    func pictureInPictureController(_ controller:AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error:Error) {
        if controller === self.controller { failed() }
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller:AVPictureInPictureController) {
        guard controller === self.controller,attached else { return }
        guard let host,let claim else { failed(); return }
        engine?.pictureEvent(.stopped,host,claim:claim,driver:self)
    }
    func pictureInPictureController(_ controller:AVPictureInPictureController,
             restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:@escaping (Bool) -> Void) {
        guard controller === self.controller,attached,began,let host,let engine,let claim else {
            completionHandler(false)
            return
        }
        engine.restorePicture(host,claim:claim,driver:self,completion:completionHandler)
    }
}
