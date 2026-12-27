// GPL-3.0 · VideoPlaybackUseCase and AdaptiveDashTrackPolicy.
// AVFoundation needs a separate muted owner to prepare a video or dubbing item.
import AVFoundation

@MainActor final class VideoQualityStandby {
    private enum Phase { case loading,seeking,sought,prerolling,ready,failed,closed }
    private var phase = Phase.loading
    private let player = AVPlayer()
    private let item:AVPlayerItem
    private let originalBuffer:TimeInterval
    init(_ item:AVPlayerItem) {
        self.item = item
        originalBuffer = item.preferredForwardBufferDuration
        item.preferredForwardBufferDuration = 3
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        player.actionAtItemEnd = .pause
        player.replaceCurrentItem(with:item)
    }

    var failed:Bool {
        phase == .closed || phase == .failed || player.currentItem !== item || player.rate != 0 ||
        player.status == .failed || item.status == .failed || player.error != nil || item.error != nil
    }
    // Inspect only the standby item's own error log. The visible player
    // still belongs to the old part, even when the two use the same CDN.
    var diagnosticItem:AVPlayerItem { item }
    var hasAudioTrack:Bool {
        !failed && item.status == .readyToPlay &&
            item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
    }
    var preparationError:NSError? {
        let engine = player.error as NSError?
        if SourceRecovery.classify(status:0,error:engine) == .denied { return engine }
        return (item.error as NSError?) ?? engine
    }
    func prepared(near position:Double,rate:Float) -> Bool {
        guard !failed,position.isFinite,position >= 0,player.status == .readyToPlay,
              item.status == .readyToPlay,player.timeControlStatus == .paused else { return false }
        switch phase {
        case .loading:
            phase = .seeking
            player.seek(to:CMTime(seconds:position,preferredTimescale:600),
                        toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] finished in
                Task { @MainActor [weak self] in
                    guard let self,self.phase == .seeking else { return }
                    self.phase = finished ? .sought : .failed
                }
            }
        case .sought:
            phase = .prerolling
            player.preroll(atRate:rate) { [weak self] finished in
                Task { @MainActor [weak self] in
                    guard let self,self.phase == .prerolling else { return }
                    self.phase = finished ? .ready : .failed
                }
            }
        case .ready:
            // A loaded opening range does not cover the current playhead.
            let target = CMTime(seconds:position,preferredTimescale:600)
            return item.loadedTimeRanges.contains { CMTimeRangeContainsTime($0.timeRangeValue,time:target) }
        default:break
        }
        return false
    }
    // Manual part selection never chases the old part's moving playhead.
    // An audio edit list can start just after zero even after successful preroll.
    func preparedForPart(at position:Double,rate:Float,requiring type:AVMediaType) -> Bool {
        let buffered = prepared(near:position,rate:rate)
        guard !failed,phase == .ready,item.status == .readyToPlay,player.status == .readyToPlay,
              player.timeControlStatus == .paused else { return false }
        let enabled = item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == type }
        guard VideoPartSwitchPolicy.Preroll.usableTrack(enabled:enabled,at:item.currentTime().seconds,
                                                        target:position) else { return false }
        if buffered { return true }
        return position == 0 && !item.isPlaybackBufferEmpty && item.loadedTimeRanges.contains {
            let range = $0.timeRangeValue
            return range.start.seconds >= 0 && range.start.seconds <= 0.1 && range.duration.seconds > 0
        }
    }
    func take() -> AVPlayerItem? {
        guard !failed,!Task.isCancelled else { stop(); return nil }
        stop()
        return item.status == .failed ? nil : item
    }
    func stop() {
        guard phase != .closed else { return }
        phase = .closed
        player.pause()
        player.cancelPendingPrerolls()
        item.cancelPendingSeeks()
        player.replaceCurrentItem(with:nil)
        item.preferredForwardBufferDuration = originalBuffer
    }
}
