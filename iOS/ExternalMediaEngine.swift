// GPL-3.0 · ExternalMediaPlayerScreen / ExternalMediaPlaybackPolicy (710).
// AVKit owns the picture and its native controls. An optional second player
// follows the picture clock, including scrubs made directly in VideoPlayer.
import AVFoundation
import Combine
import Observation
import UIKit

@MainActor @Observable final class ExternalMediaEngine {
    private(set) var player = AVPlayer()
    private(set) var playing = false
    private(set) var advanced = false
    private(set) var buffering = false
    private(set) var clock:Double = 0
    private(set) var duration:Double = 0
    private(set) var error:String?
    private(set) var ended = false
    private(set) var wantsPlay = false
    private(set) var rate:Float = 1
    private(set) var restartNotice:String?
    @ObservationIgnored private var failedIntent:Bool?
    var resumeIntent:Bool { failedIntent ?? wantsPlay }
    var resumePosition:Double {
        guard !live,ready,move == nil,player.currentItem != nil,error == nil else { return clock }
        let position = player.currentTime().seconds
        return valid(position) ? position : clock
    }

    @ObservationIgnored private var companion:AVPlayer?
    @ObservationIgnored private var observers = Set<AnyCancellable>()
    @ObservationIgnored private var sampler:Task<Void,Never>?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var move:UUID?
    @ObservationIgnored private var initialPosition:Double?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var live = false
    @ObservationIgnored private var liveOffset:Double = 0
    @ObservationIgnored private var lastProgress:Double = 0
    @ObservationIgnored private var lastCorrection:Double = 0
    @ObservationIgnored private var lastPicture:Double = 0
    @ObservationIgnored private var observedPicture = false
    @ObservationIgnored private var lastAudio:Double = 0
    private var now:Double { ProcessInfo.processInfo.systemUptime }

    init() {}

    func open(_ route:ExternalMediaRoute,live:Bool,at:Double,autoplay:Bool,rate:Float,muted:Bool = false) {
        close()
        self.live = live
        self.rate = limited(rate)
        wantsPlay = autoplay
        if !live,at > 0,valid(at) { initialPosition = at; clock = at }
        guard let main = item(route.url,userAgent:route.userAgent) else {
            fail("播放地址不可用，请更换线路")
            return
        }
        if let url = route.audio {
            guard let sound = item(url,userAgent:route.userAgent) else {
                fail("音轨地址不可用，请更换线路")
                return
            }
            let audio = AVPlayer(playerItem:sound)
            audio.allowsExternalPlayback = false
            audio.isMuted = muted
            companion = audio
        }
        suspended = UIApplication.shared.applicationState == .background
        buffering = true
        lastProgress = now
        // A fresh player also recovers from terminal AVPlayer.status == .failed.
        let next = AVPlayer(playerItem:main)
        next.defaultRate = self.rate
        next.isMuted = muted
        if companion != nil {
            // Prevent an embedded soundtrack from doubling the external audio.
            // AVKit's mute switch remains independent of this volume setting.
            next.volume = 0
            next.allowsExternalPlayback = false
        }
        player = next
        observe(main,token:session)
        let token = session
        sampler = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self?.session == token else { return }
                self?.sample()
                let idle = self?.playing != true && self?.buffering != true
                do { try await Task.sleep(for:.milliseconds(idle ? 350 : 120)) } catch { return }
            }
        }
    }

    // The caller authorizes a resolved stream. No Service session, cookies,
    // account headers, extension-supplied headers or URL credentials here.
    private func item(_ url:URL,userAgent:String) -> AVPlayerItem? {
        guard let scheme = url.scheme?.lowercased(),scheme == "https" || scheme == "http",
              url.host?.isEmpty == false,url.user == nil,url.password == nil else { return nil }
        var options:[String:Any] = [AVURLAssetHTTPCookiesKey:[HTTPCookie]()]
        let agent = userAgent.trimmingCharacters(in:.whitespacesAndNewlines)
        if !agent.isEmpty,agent.utf8.count <= 512,agent.rangeOfCharacter(from:.controlCharacters) == nil {
            options[AVURLAssetHTTPUserAgentKey] = agent
        }
        return AVPlayerItem(asset:AVURLAsset(url:url,options:options))
    }

    func close() {
        releaseItems()
        advanced = false
        clock = 0
        duration = 0
        error = nil
        failedIntent = nil
        restartNotice = nil
        ended = false
        rate = 1
    }

    private func releaseItems() {
        session = UUID()
        move = nil
        sampler?.cancel()
        sampler = nil
        observers.removeAll()
        func detach(_ output:AVPlayer) {
            output.pause()
            output.currentItem?.cancelPendingSeeks()
            output.replaceCurrentItem(with:nil)
        }
        detach(player)
        if let companion { detach(companion) }
        companion = nil
        ready = false
        suspended = false
        live = false
        liveOffset = 0
        initialPosition = nil
        lastCorrection = 0
        lastPicture = 0
        observedPicture = false
        lastAudio = 0
        playing = false
        buffering = false
        wantsPlay = false
    }

    private func fail(_ message:String) {
        // Preserve the last good VOD position for retry or a different route.
        // Never pass through NSError descriptions containing signed URLs.
        failedIntent = wantsPlay
        releaseItems()
        ended = false
        error = message
    }

    private func limited(_ value:Float) -> Float {
        guard !live,value.isFinite,value > 0 else { return 1 }
        return min(3,max(0.5,value))
    }
    private func valid(_ seconds:Double) -> Bool {
        ExternalMediaPolicy.Handoff.valid(seconds)
    }
    func speed(_ value:Float) {
        rate = limited(value)
        player.defaultRate = rate
        if ready,wantsPlay,move == nil,!suspended {
            player.rate = rate
            if companion?.timeControlStatus == .playing { companion?.rate = rate }
        }
    }
    func play() {
        guard player.currentItem != nil,error == nil else { return }
        wantsPlay = true
        if ended || (!live && duration > 0 && clock >= duration) {
            if live { jumpToLiveEdge() } else { seek(0) }
        } else if ready,move == nil,!suspended,player.rate == 0 {
            lastProgress = now
            start()
        }
    }
    func pause() {
        wantsPlay = false
        stopClocks()
        buffering = player.currentItem != nil && (!ready || move != nil)
    }
    private func stopClocks() {
        player.pause()
        companion?.pause()
        playing = false
    }
    private func start() {
        guard ready,wantsPlay,!suspended,move == nil,!ended else { return }
        buffering = true
        player.rate = rate
        if let companion,player.timeControlStatus == .playing {
            companion.isMuted = player.isMuted
            companion.rate = rate
        }
    }

    func seek(_ seconds:Double) {
        guard !live,seconds.isFinite,valid(max(0,seconds)),player.currentItem != nil else { return }
        let target = duration > 0 ? min(duration,max(0,seconds)) : max(0,seconds)
        clock = target
        if !ready { initialPosition = target; return }
        reposition(CMTime(seconds:target,preferredTimescale:600))
    }
    func jumpToLiveEdge() {
        guard live,ready,!suspended,error == nil else { return }
        wantsPlay = true
        reposition(.positiveInfinity)
    }
    private func reposition(_ time:CMTime) {
        let ticket = UUID()
        move = ticket
        ended = false
        buffering = true
        stopClocks()
        lastProgress = now
        player.currentItem?.cancelPendingSeeks()
        companion?.currentItem?.cancelPendingSeeks()
        let tolerance:CMTime = live ? .positiveInfinity : .zero
        player.seek(to:time,toleranceBefore:tolerance,toleranceAfter:tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self,self.move == ticket else { return }
                // AVKit may have superseded our seek. Always read its actual landing point.
                self.move = nil
                self.pictureJumped()
            }
        }
    }

    // Live HLS renditions can use different timeline origins. Prefer program
    // dates, then corresponding seekable windows, then the initial offset.
    private func audioPosition(_ picture:Double,_ audio:AVPlayer) -> Double {
        guard live else { return picture }
        if let a = audio.currentItem?.currentDate(),let v = player.currentItem?.currentDate() {
            let next = audio.currentTime().seconds + v.timeIntervalSince(a)
            if valid(next) { return next }
        }
        if let videoWindow = player.currentItem?.seekableTimeRanges.last?.timeRangeValue,
           let audioWindow = audio.currentItem?.seekableTimeRanges.last?.timeRangeValue {
            let next = picture + audioWindow.end.seconds - videoWindow.end.seconds
            if valid(next) { return next }
        }
        return max(0,picture + liveOffset)
    }
    private func pictureJumped(fromControls:Bool = false) {
        guard ready,move == nil,!suspended else { return }
        let position = player.currentTime().seconds
        guard valid(position) else { return }
        observedPicture = false
        clock = position
        if fromControls,player.rate == 0,player.timeControlStatus == .paused {
            wantsPlay = false
            companion?.pause()
        }
        if !live,duration > 0,position >= duration {
            finish()
            return
        }
        if live || duration == 0 || position < duration - 0.05 { ended = false }
        lastProgress = now
        if let companion { align(companion,to:audioPosition(position,companion)) }
        else if wantsPlay { start() }
        else { buffering = false }
    }
    private func align(_ audio:AVPlayer,to target:Double) {
        guard valid(target) else { return }
        let ticket = UUID()
        move = ticket
        buffering = true
        stopClocks()
        let tolerance = CMTime(seconds:live ? 0.15 : 0.02,preferredTimescale:600)
        audio.seek(to:CMTime(seconds:target,preferredTimescale:600),
                   toleranceBefore:tolerance,toleranceAfter:tolerance) { [weak self] landed in
            Task { @MainActor in
                guard let self,self.move == ticket else { return }
                self.move = nil
                guard landed else {
                    self.fail("独立音轨无法定位到当前画面，请重试或更换线路")
                    return
                }
                self.lastCorrection = self.now
                self.buffering = false
                self.start()
            }
        }
    }

    private func observe(_ item:AVPlayerItem,token:UUID) {
        func listen(_ name:Notification.Name,_ object:AnyObject? = nil,
                    action:@escaping @MainActor (ExternalMediaEngine) -> Void) {
            NotificationCenter.default.publisher(for:name,object:object)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self,self.session == token else { return }
                        action(self)
                    }
                }.store(in:&observers)
        }
        listen(AVPlayerItem.didPlayToEndTimeNotification,item) { $0.finish() }
        listen(AVPlayerItem.failedToPlayToEndTimeNotification,item) { $0.fail("视频播放中断，请重试或更换线路") }
        if let audio = companion?.currentItem {
            listen(AVPlayerItem.failedToPlayToEndTimeNotification,audio) { $0.fail("音轨播放中断，请更换线路") }
        }
        listen(AVPlayerItem.timeJumpedNotification,item) { $0.pictureJumped(fromControls:true) }
        listen(UIApplication.didEnterBackgroundNotification) { engine in
            engine.suspended = true
            engine.stopClocks()
            engine.buffering = false
        }
        listen(UIApplication.didBecomeActiveNotification) { engine in
            guard engine.suspended else { return }
            engine.suspended = false
            engine.lastProgress = engine.now
            if engine.ready { engine.pictureJumped() }
        }
        player.publisher(for:\.rate,options:[.new]).sink { [weak self] _ in
            Task { @MainActor in
                guard let self,self.session == token else { return }
                self.systemControlsChanged()
            }
        }.store(in:&observers)
    }

    private func systemControlsChanged() {
        guard !suspended else {
            if player.rate != 0 { stopClocks() }
            return
        }
        // A failure pauses AVPlayer before the sampler sees it. That
        // automatic rate change is not a user pause to carry into retry.
        guard player.status != .failed,player.currentItem?.status != .failed else { return }
        let actual = player.rate
        if actual > 0 {
            if !wantsPlay { lastProgress = now }
            wantsPlay = true
            ended = false
            rate = limited(actual)
            if !ready || move != nil { player.pause(); return }
            if player.defaultRate != rate { player.defaultRate = rate }
            if actual != rate { player.rate = rate }
            if companion?.timeControlStatus == .playing { companion?.rate = rate }
        } else if ready,move == nil,player.timeControlStatus == .paused {
            wantsPlay = false
            companion?.pause()
            playing = false
            buffering = false
        }
    }

    private func finish() {
        guard move == nil,!ended else { return }
        if live { fail("直播已结束或连接中断"); return }
        let position = player.currentTime().seconds
        if duration > 0,valid(position),position + 0.5 < duration { return }
        pause()
        if duration > 0 { clock = duration }
        ended = true
    }

    private func sample() {
        guard !suspended,let item = player.currentItem else { return }
        if player.status == .failed || item.status == .failed {
            fail("视频无法播放，请检查网络或更换线路")
            return
        }
        if companion?.status == .failed || companion?.currentItem?.status == .failed {
            fail("独立音轨无法播放，请更换线路")
            return
        }
        let length = item.duration.seconds
        if !live,valid(length),length > 0,length != duration { duration = length }
        let time = now
        if (!ready || move != nil || wantsPlay),time-lastProgress > 20 {
            fail(!ready ? "媒体加载超时，请重试或更换线路" : "音视频长时间未响应，请重试或更换线路")
            return
        }
        if !ready {
            guard item.status == .readyToPlay,companion == nil || companion?.currentItem?.status == .readyToPlay else { return }
            ready = true
            lastProgress = time
            if live,let audio = companion {
                let offset = audio.currentTime().seconds - player.currentTime().seconds
                if offset.isFinite { liveOffset = offset }
            }
            let initialPosition = self.initialPosition
            self.initialPosition = nil
            if let initialPosition,ExternalMediaPolicy.Handoff.fits(initialPosition,duration:duration) {
                seek(initialPosition)
            } else {
                // Clamping an obsolete position to the end would mark a
                // shorter replacement as watched and advance the queue.
                if initialPosition != nil {
                    clock = 0
                    restartNotice = "原进度超出当前线路时长，已回到开头。"
                }
                buffering = false
                start()
            }
            return
        }
        guard move == nil,!ended else { return }
        let position = player.currentTime().seconds
        guard valid(position) else { return }
        if clock != position { clock = position }
        guard wantsPlay,player.timeControlStatus == .playing,player.rate > 0 else {
            if let companion,companion.rate != 0 { companion.pause() }
            playing = false
            buffering = wantsPlay
            return
        }
        var synced = true
        if let audio = companion {
            if audio.isMuted != player.isMuted { audio.isMuted = player.isMuted }
            let target = audioPosition(position,audio)
            let actual = audio.currentTime().seconds
            let difference = abs(target-actual)
            let length = audio.currentItem?.duration.seconds ?? 0
            let exhausted = !live && valid(length) && length > 0 && target >= length
            if exhausted,duration > length + 3 {
                fail("独立音轨过早结束，请更换线路")
                return
            }
            if !exhausted {
                if difference > 0.24,time-lastCorrection > 0.8 {
                    align(audio,to:target)
                    return
                }
                if audio.rate != rate { audio.rate = rate }
                synced = audio.timeControlStatus == .playing && valid(actual) && difference <= 0.24 && actual != lastAudio
                lastAudio = actual
            }
        }
        if synced,position != lastPicture {
            lastProgress = time
            if observedPicture,position > lastPicture { advanced = true }
        }
        observedPicture = synced
        lastPicture = position
        playing = synced
        buffering = !synced
    }
}
