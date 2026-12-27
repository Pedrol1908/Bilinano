// GPL-3.0 · PortraitWifiPreloadQueue. The pager owns the current video,
// the one eligible successor, and invalidation on network or slot changes.
import AVFoundation

@MainActor final class PortraitWarmPlayer {
    @MainActor private final class Track {
        let item:AVPlayerItem
        let player:AVPlayer
        private let originalBuffer:TimeInterval
        private var started = false
        private var result:Bool?
        private var detached = false

        init(_ asset:AVURLAsset) {
            let next = AVPlayerItem(asset:asset)
            originalBuffer = next.preferredForwardBufferDuration
            next.preferredForwardBufferDuration = PortraitPreloadPolicy.warmSeconds
            item = next
            let holder = AVPlayer()
            // No player view, remote command targets, AVAudioSession setup,
            // external route or playback command belongs to the preload.
            holder.isMuted = true
            holder.volume = 0
            holder.allowsExternalPlayback = false
            holder.preventsDisplaySleepDuringVideoPlayback = false
            holder.audiovisualBackgroundPlaybackPolicy = .pauses
            holder.actionAtItemEnd = .pause
            holder.replaceCurrentItem(with:next)
            player = holder
        }

        private var eligible:Bool {
            !detached && player.currentItem === item && player.rate == 0 &&
            player.timeControlStatus == .paused && player.status == .readyToPlay &&
            item.status == .readyToPlay && player.error == nil && item.error == nil
        }
        var usable:Bool { eligible && result == true }
        var failed:Bool {
            detached || player.currentItem !== item || player.rate != 0 ||
            player.status == .failed || item.status == .failed || result == false
        }
        func primeIfReady() {
            // AVPlayer requires a zero rate and a ready player before preroll.
            guard !started,eligible else { return }
            started = true
            player.preroll(atRate:1) { [weak self] success in
                Task { @MainActor [weak self] in
                    guard let self,!self.detached else { return }
                    self.result = success
                }
            }
        }

        var buffered:Bool {
            guard usable else { return false }
            let duration = item.duration.seconds
            let goal = duration.isFinite && duration > 0 ? min(duration,PortraitPreloadPolicy.warmSeconds) : PortraitPreloadPolicy.warmSeconds
            let playhead = item.currentTime().seconds
            guard playhead.isFinite,playhead >= 0 else { return false }
            // Do not count the sum of disjoint segments as a continuous head.
            var through = playhead
            for value in item.loadedTimeRanges {
                let range = value.timeRangeValue
                let begin = range.start.seconds,end = CMTimeRangeGetEnd(range).seconds
                guard begin.isFinite,end.isFinite,end > begin,begin <= through+0.05 else { continue }
                through = max(through,end)
                if through >= goal-0.05 { return true }
            }
            return false
        }

        func detach() {
            guard !detached else { return }
            detached = true
            player.pause()
            player.cancelPendingPrerolls()
            player.replaceCurrentItem(with:nil)
            item.preferredForwardBufferDuration = originalBuffer
        }
    }

    private var pending:[AVURLAsset]
    private var tracks:[Track] = []
    private var preparing = false
    private var closed = false

    init(video:AVURLAsset,audio:AVURLAsset?) {
        pending = [video]
        if let audio { pending.append(audio) }
    }

    func prepare() async {
        guard !closed,!preparing,!pending.isEmpty else { return }
        guard !Task.isCancelled else { stop(); return }
        preparing = true
        defer { preparing = false }
        tracks = pending.map { Track($0) }
        pending.removeAll()
        // A preferred duration is a hint to AVFoundation, not a byte quota.
        // Give short clips and absent range reports a bounded preparation time.
        let deadline = ContinuousClock.now.advanced(by:.seconds(8))
        while !closed {
            guard !Task.isCancelled,!tracks.contains(where:{ $0.failed }) else { stop(); return }
            for track in tracks { track.primeIfReady() }
            if tracks.allSatisfy({ $0.buffered }) { return }
            if ContinuousClock.now >= deadline {
                if !tracks.allSatisfy({ $0.usable }) { stop() }
                return
            }
            do { try await Task.sleep(for:.milliseconds(60)) }
            catch { stop(); return }
        }
    }

    // Detach every item from its silent holder before either item can enter
    // the foreground player. Never hand off half of a DASH video/audio pair.
    var available:Bool {
        !closed && !tracks.isEmpty && tracks.allSatisfy({ $0.usable })
    }

    func take() -> (AVPlayerItem?,AVPlayerItem?) {
        guard available,!Task.isCancelled else {
            stop()
            return (nil,nil)
        }
        let video = tracks[0].item
        let audio = tracks.count == 2 ? tracks[1].item : nil
        stop()
        guard video.status != .failed,audio?.status != .failed else { return (nil,nil) }
        return (video,audio)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        pending.removeAll()
        for track in tracks { track.detach() }
        tracks.removeAll()
    }
}
