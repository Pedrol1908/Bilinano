// GPL-3.0 · port of playback/session, ResumePlaybackPolicy, SleepTimerFadePolicy,
// AudioStreamSelectionPolicy, OfflineVideoRoutingPolicy and ListenVideoScreen.
import SwiftUI
import AVKit
import AVFAudio
import MediaPlayer
import Network

import AVFoundation
import AudioToolbox
import MediaToolbox
import Synchronization
import Combine

// Each tap owns one processor. Its mutable sample state is accessed only by
// MediaToolbox. The UI observes an atomic flag, never the backing buffers.
private final class StereoTap {
    private var pcm:StereoPCM
    private var layout:AudioStreamBasicDescription?
    private let state = Atomic<Int>(0)
    private let running = Atomic<Bool>(true)
    init(_ mode:StereoPCM.Mode) { pcm = StereoPCM(mode) }
    var status:Int { state.load(ordering:.relaxed) }
    func disable() { running.store(false,ordering:.releasing) }
    private static func instance(_ tap:MTAudioProcessingTap) -> StereoTap {
        Unmanaged<StereoTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }
    private func prepare(_ f:AudioStreamBasicDescription) {
        layout = nil
        // MediaToolbox may prepare the same tap again after a flush or
        // sample-rate change. Keep the gain reached by the previous block.
        let flags = f.mFormatFlags
        let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
        let floating = flags & kAudioFormatFlagIsFloat != 0
        guard f.mFormatID == kAudioFormatLinearPCM,f.mChannelsPerFrame == 2,
              flags & kAudioFormatFlagIsBigEndian == 0,flags & kAudioFormatFlagIsPacked != 0,
              floating ? f.mBitsPerChannel == 32 : (f.mBitsPerChannel == 16 && flags & kAudioFormatFlagIsSignedInteger != 0),
              f.mBytesPerFrame == (f.mBitsPerChannel/8)*(planar ? 1 : 2) else {
            state.store(-1,ordering:.relaxed)
            return
        }
        pcm.prepare(f.mSampleRate)
        layout = f
        state.store(0,ordering:.relaxed)
    }
    private func process(_ list:UnsafeMutablePointer<AudioBufferList>,frames:Int) {
        guard frames > 0,frames <= 1_048_576,running.load(ordering:.acquiring),let layout else { return }
        let planar = layout.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let bytes = Int(layout.mBitsPerChannel)/8
        let step = planar ? 1 : 2
        let needed = frames*step*bytes
        guard buffers.count == (planar ? 2 : 1),Int(buffers[0].mNumberChannels) == step,
              Int(buffers[0].mDataByteSize) >= needed,let left = buffers[0].mData,
              Int(bitPattern:left) % bytes == 0 else { state.store(-1,ordering:.relaxed); return }
        let right:UnsafeMutableRawPointer
        if planar {
            guard buffers[1].mNumberChannels == 1,Int(buffers[1].mDataByteSize) >= needed,
                  let second = buffers[1].mData,second != left,Int(bitPattern:second) % bytes == 0 else {
                state.store(-1,ordering:.relaxed)
                return
            }
            right = second
        } else { right = left.advanced(by:bytes) }
        if bytes == 4 {
            pcm.render(left.assumingMemoryBound(to:Float.self),right.assumingMemoryBound(to:Float.self),frames:frames,step:step)
        } else {
            pcm.render(left.assumingMemoryBound(to:Int16.self),right.assumingMemoryBound(to:Int16.self),frames:frames,step:step)
        }
        state.store(1,ordering:.relaxed)
    }
    func create() -> MTAudioProcessingTap? {
        let retained = Unmanaged.passRetained(self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version:kMTAudioProcessingTapCallbacksVersion_0,clientInfo:retained.toOpaque(),
            init:{ _,info,storage in storage.pointee = info },
            finalize:{ tap in
                Unmanaged<StereoTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },prepare:{ tap,_,format in
                StereoTap.instance(tap).prepare(format.pointee)
            },unprepare:{ tap in
                let value = StereoTap.instance(tap)
                value.layout = nil
                value.state.store(0,ordering:.relaxed)
            },process:{ tap,count,_,buffers,frames,flags in
                let result = MTAudioProcessingTapGetSourceAudio(tap,count,buffers,flags,nil,frames)
                guard result == noErr,frames.pointee >= 0,frames.pointee <= count else {
                    frames.pointee = 0
                    flags.pointee = .init()
                    StereoTap.instance(tap).state.store(-2,ordering:.relaxed)
                    return
                }
                guard frames.pointee > 0 else { return } // retain the end-of-stream flags
                StereoTap.instance(tap).process(buffers,frames:frames.pointee)
            })
        var tap:MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,&tap)
        guard status == noErr,let tap else { retained.release(); return nil }
        return tap
    }
}

@MainActor @Observable final class Transport {
    private struct AudioChoiceState: Equatable { let request:Int; let sound:Streams.Sound? }
    let enhancement = PlayerEnhancementSession()
    private(set) var player = AVPlayer()
    private var sound = AVPlayer()
    @ObservationIgnored private weak var display:AVPlayerViewController?
    @ObservationIgnored private weak var landscapeExitOwner:AVPlayerViewController?
    func retainLandscapeOnBack() { landscapeExitOwner = display }
    func consumeLandscapeBack(_ view:AVPlayerViewController?) -> Bool {
        guard let view,view === landscapeExitOwner else { return false }
        landscapeExitOwner = nil
        return true
    }
    @ObservationIgnored private var surfaceWatch = SurfaceWatch()
    @ObservationIgnored private var waitingForSwitchFrame = false
    @ObservationIgnored private var trackWatch = AudioTrackWatch()
    private(set) var firstFrame = false
    private(set) var automaticEntry = false
    private(set) var entryPoster:String?
    func stageEntryCover(_ url:String) {
        guard original == nil,seat.detail == nil,seat.floating == nil else { return }
        entryPoster = url
    }
    var controlsPulse = 0
    var dragPreview: Double?
    @ObservationIgnored weak var customScreen: UIView?
    @ObservationIgnored var requestInlinePortrait:(@MainActor () -> Bool)?
    var userMuted: Bool { mutedByUser }
    private func applyUserMute(_ value:Bool) {
        mutedByUser = value
        player.isMuted = value
        sound.isMuted = value
    }
    private func ownsMute(_ library:Library) -> Bool {
        guard historyScope == library.historyScope,owner == library.account?.id,displacedIntent == nil else { return false }
        return audioOnly ? (library.listener === self && library.activeVideo == nil) : library.activeVideo === self
    }
    func setUserMute(_ value: Bool) {
        applyUserMute(value)
        if let library { library.playbackMute.record(value,active:ownsMute(library)) }
    }
    private func inheritMute() {
        guard let library,ownsMute(library),library.playbackMute.muted != mutedByUser else { return }
        applyUserMute(library.playbackMute.muted)
    }
    var bufferedTo: Double {
        guard duration > 0, let main = player.currentItem else { return 0 }
        if offline { return duration }
        let video = Self.forward(main)
        let available = sound.currentItem.map { min(video,Self.forward($0)) } ?? video
        return min(duration, clock + available)
    }
    private(set) var inPictureInPicture = false
    var waitingForFrame:Bool {
        !firstFrame && !audioOnly && !inPictureInPicture && !usingProjection && !live &&
            error == nil && (busy || ready || entryPoster != nil) && !player.isExternalPlaybackActive
    }
    // Only the active PiP host is retained by the library. The engine has
    // a weak library reference and ignores callbacks from replaced hosts.
    struct PictureSession {
        let controller:AVPlayerViewController
        let delegate:NativePlayer.Coordinator
        let handoff:PictureHandoff
        let detail:UUID?
    }
    @ObservationIgnored var seat = VideoSeat()
    var rotationHost:(scene:UIWindowScene,source:PlayerRotation.Source)? {
        guard seat.ownsDetail,let detail = seat.detail,let display,display.player === player,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              owner == library.account?.id,historyScope == library.historyScope,
              !controlsLocked,ready,error == nil,!audioOnly,!live,!portraitPager,
              let window = display.viewIfLoaded?.window,let scene = window.windowScene,
              scene.traitCollection.userInterfaceIdiom == .phone,
              PlayerRotation.wholeWindow(scene.coordinateSpace.bounds.size,screen:scene.screen.bounds.size),
              let origin = PlayerRotation.Source(detail:detail,playback:iteration,route:outputRevision,
                  window:ObjectIdentifier(window),foreground:scene.activationState == .foregroundActive,
                  focused:window.isKeyWindow,picture:requestingPicture || inPictureInPicture || detachedPicture,
                  receiver:usingProjection || player.isExternalPlaybackActive || dlna.active || dlna.busy,
                  interrupted:interruption.active || displacedIntent != nil)
        else { return nil }
        return (scene,origin)
    }
    @ObservationIgnored var sensorLandscape:(mask:UIInterfaceOrientationMask,source:PlayerRotation.Source)?
    @ObservationIgnored private weak var miniPictureScene:UIWindowScene?
    var miniSceneID:String? {
        let live = display?.viewIfLoaded?.window?.windowScene
        let retained = (inPictureInPicture || requestingPicture || detachedPicture) ? miniPictureScene : nil
        guard let scene = live ?? retained,scene.activationState != .unattached else { return nil }
        return scene.session.persistentIdentifier
    }
    var miniPlaybackScene:UIWindowScene? {
        guard seat.floating != nil,let display,display.player === player else { return nil }
        return display.viewIfLoaded?.window?.windowScene
    }
    var miniResumeRotation:MiniFullscreenRotation? {
        guard let resume = library?.resumedVideo,resume.expanded,resume.id == seat.detail,
              resume.session.engine === self,resume.session.scope == historyScope else { return nil }
        return resume.rotation
    }
    @ObservationIgnored private var detachedPicture = false
    @ObservationIgnored private var pictureDriver:SystemPicture?
    @ObservationIgnored private var pictureRestore:Task<Void,Never>?
    @ObservationIgnored private var pictureRequest:PictureRestoreRequest?
    private var pictureDestination:PictureHandoff.Destination? { pictureRequest?.target }
    private var restoringID:UUID? { pictureDestination?.detail }
    @ObservationIgnored private var pictureWait:Task<Void,Never>?
    private(set) var picturePreparation:PictureLaunch.Preparation?
    private(set) var requestingPicture = false
    var pictureFailure:String?
    private var validPictureOwner:Bool {
        guard let library,library.activeVideo === self,let source,source.interactive != true,
              historyScope == library.historyScope,owner == library.account?.id,
              !library.privacy.locked,!audioOnly,!usingProjection,!player.isExternalPlaybackActive else { return false }
        return true
    }
    var pictureLaunch:PictureLaunch? {
        guard validPictureOwner,library?.showLogin == false,ready,error == nil,!dlna.active,!dlna.busy,!interruption.active,
              displacedIntent == nil,!storySwitching,storyPrompt == nil,!checkingMP4,!changingLanguage,
              let main = player.currentItem,main.status != .failed,sound.currentItem?.status != .failed
        else { return nil }
        return PictureLaunch(session:iteration,pair:failurePair)
    }
    // A seek that was already pending at the tap may settle. Another
    // seek, source selection or audio output supersedes that tap, even
    // if the user goes back to the same media before AVKit calls us.
    var pictureStartup:PictureLaunch.Startup? {
        guard let launch = pictureLaunch,!preparingSelection,!interacting,dragPreview == nil,
              !bulletScrubbing,!heldRate.pressing,!controlsLocked,!sleepDeadlinePassed,
              library?.sleepFinished == nil,manualAudio == nil,audioHandoff == nil,
              !bluetoothResume.pending,reportedDenial == nil,!queuedAudioPause else { return nil }
        return .init(launch:launch,seek:seekRevision,output:routeAudio.visit,selection:recoverySelection.revision)
    }
    private var pictureStage:PictureLaunch.Startup.Stage {
        let moving = pendingSeek != nil || seekWaiting || audioSeek != nil
        let switching = awaitingPartOutput || awaitingSound || pendingRateAudio || confirmingLanguage ||
            qualitySwitch.pending != nil || audioSwitch.pending != nil
        return PictureLaunch.Startup.stage(seeking:moving,tracks:switching,
            rendered:!busy && (firstFrame || live) && handoffItemsReady)
    }
    // Only control the native entry before a handoff. Changing this flag
    // on a running controller may stop its window during a playlist change.
    var nativePictureAvailable:Bool {
        if inPictureInPicture { return pictureDriver == nil }
        return !requestingPicture && pictureStartup != nil && pictureStage == .system
    }
    func automaticPicture(_ behavior:PlaybackExitBehavior) -> Bool {
        PictureLaunch.automatic(enabled:sessionExit(behavior).automaticPicture,
            active:!inPictureInPicture && nativePictureAvailable,
            playing:playing && player.timeControlStatus == .playing,frame:firstFrame,live:live)
    }
    var canRequestPicture:Bool {
        guard !requestingPicture,!inPictureInPicture,pictureStartup != nil else { return false }
        return AVPictureInPictureController.isPictureInPictureSupported()
    }
    func pictureStep(_ request:PictureLaunch.Preparation,rendered:Bool,possible:Bool) -> PictureLaunch.Step {
        guard picturePreparation?.id == request.id else { return .discard }
        return request.startup.step(current:pictureStartup,stage:pictureStage,rendered:rendered,possible:possible)
    }
    func submittingPicture(_ token:UUID) -> Bool {
        guard let request = picturePreparation,request.cancellable(by:token),request.startup == pictureStartup,
              pictureStage == .system else { return false }
        picturePreparation?.stage = .submitted
        return true
    }
    private var backgroundChoices = PlayerBackgroundChoices()
    @ObservationIgnored private var windowPause = PlaybackLifetimePolicy()
    @ObservationIgnored private var windowPauseOutput:[String] = []
    private var windowPlaybackOutput:[String] {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty,outputs.allSatisfy({ !$0.uid.isEmpty && $0.portType != .airPlay }) else { return [] }
        return outputs.map { $0.portType.rawValue + "|" + $0.uid }.sorted()
    }
    func discardWindowPause() {
        windowPause.discard()
        windowPauseOutput = []
    }
    private var windowIdentity:PlaybackLifetimePolicy.Identity? {
        guard !audioOnly,!live,!portraitPager,!inPictureInPicture,!requestingPicture,!detachedPicture,
              !usingProjection,!player.isExternalPlaybackActive,!dlna.active,!dlna.busy,!interacting,
              !storySwitching,storyPrompt == nil,story == nil,!interruption.active,
              !bluetoothResume.pending,foldOwner == nil,displacedIntent == nil,
              let source,source.kind == .video,source.episode == 0,source.interactive != true,source.cid > 0,
              seat.ownsDetail,let detail = seat.detail,let library,library.activeVideo === self,
              !library.privacy.enabled,!library.showLogin,library.sleepFinished == nil,
              library.pictureOwner == nil,library.mini == nil,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let display,display.player === player,
              let scene = display.viewIfLoaded?.window?.windowScene,
              ready,!busy,error == nil,pendingSeek == nil,player.status != .failed,
              player.currentItem?.status == .readyToPlay,
              sound.currentItem == nil || sound.currentItem?.status == .readyToPlay
        else { return nil }
        return .init(media:source.key,scope:scope,player:iteration,pair:failurePair,detail:detail,
                     route:outputRevision,window:scene.session.persistentIdentifier,seek:seekRevision,
                     deadline:countdown,afterCurrent:afterCurrent)
    }
    private var playbackWindow:PlaybackLifetimePolicy.Window {
        let app = UIApplication.shared.applicationState
        // AVKit has no public stashed-at-edge callback. Only relinquish
        // either kind of PiP on stop, failure or explicit teardown.
        let picture = !audioOnly && (inPictureInPicture || requestingPicture)
        let window = audioOnly ? nil : display?.viewIfLoaded?.window
        let scene = window?.windowScene
        let foreground = app != .background && (scene.map { $0.activationState == .foregroundActive ||
            $0.activationState == .foregroundInactive } ?? true)
        let active = scene.map { $0.activationState == .foregroundActive } ?? (app == .active)
        return .resolve(foreground:foreground,active:active,picture:picture,
            visible:window.map { !$0.isHidden && $0.alpha > 0 } ?? false,
            size:scene?.coordinateSpace.bounds.size,screen:scene?.screen.bounds.size)
    }
    // MiniPlayerManager.prepareForBackgroundTransition. Refresh the active
    // session before lock/suspension, without issuing play or reactivating
    // audio during an interruption. No extra scene listeners are installed.
    func playbackWindowInactive(_ behavior:PlaybackExitBehavior,returning:Bool) {
        guard let library,ownsMute(library),!audioOnly,!library.privacy.locked else { return }
        let window = playbackWindow
        if returning {
            if window.visiblePlayback { playbackWindowReturned() }
            return
        }
        guard window.prepareAudio(enabled:sessionExit(behavior).background,
            playing:player.timeControlStatus == .playing,requested:requestedPlay,
            blocked:!ready || error != nil || interruption.active || audioHandoff != nil || queuedAudioPause ||
                sleepDeadlinePassed || dlna.active || dlna.busy || usingProjection || player.isExternalPlaybackActive)
        else { return }
        applyExitBehavior(behavior)
        if remoteSession == nil,library.remoteOwner == nil { configureRemote() }
        if controlsThisSession { updateNowPlaying() }
    }
    func playbackWindowStopped(_ behavior:PlaybackExitBehavior) {
        // A second scene can background while this player's window remains
        // foreground-active. Do not commandeer an unrelated scene's player.
        if UIApplication.shared.applicationState == .active,display?.viewIfLoaded?.window != nil,
           playbackWindow.visiblePlayback { return }
        // Release speculative work, never the active DASH pair, a pending
        // handoff or an explicit quality request.
        if playbackWindow == .background,!audioOnly,!dlna.active,!usingProjection {
            cancelPreheat()
            cancelUpgrade(preservingManual:true)
        }
        let keep = sessionExit(behavior).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture)
        let status = player.timeControlStatus
        let retain = PlaybackLifetimePolicy.shouldRetain(
            keep:keep,leaving:!seat.ownsDetail || displacedIntent != nil,requested:requestedPlay,
            moving:status == .playing && player.rate > 0,waiting:status == .waitingToPlayAtSpecifiedRate,
            suppressed:interruption.active || bluetoothResume.pending || error != nil)
        let before = retain ? windowIdentity : nil
        let outputs = before == nil ? [] : windowPlaybackOutput
        if ready,hasPlayed,!live,!dlna.active,!usingProjection {
            samplePosition()
            updateHeartbeat(flush:true)
            save(background:true)
        }
        // pause() invalidates earlier claims, flushes position and stops both
        // DASH tracks. Only publish an intent after the pause has landed.
        applyExitBehavior(behavior,backgrounded:true)
        guard let before,before == windowIdentity,!outputs.isEmpty,outputs == windowPlaybackOutput,
              !requestedPlay,!playing,player.rate == 0,sound.rate == 0 else { return }
        windowPause.suspend(before,seconds:player.currentTime().seconds,duration:duration)
        if windowPause.pending { windowPauseOutput = outputs }
    }
    func playbackWindowReturned() {
        // Ignore an activation from a different window. The owning window
        // will receive its own foreground event.
        let window = playbackWindow
        guard window.visiblePlayback else { return }
        player.preventsDisplaySleepDuringVideoPlayback = window.keepScreenOn(audioOnly:audioOnly,departing:false)
        sound.preventsDisplaySleepDuringVideoPlayback = false
        guard windowPause.pending,UIApplication.shared.applicationState == .active,
              window != .picture else { return }
        if expireSleepTimer() { discardWindowPause(); return }
        let session = AVAudioSession.sharedInstance()
        let allowed = UIApplication.shared.applicationState == .active &&
            !sessionExit(.read()).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture) &&
            !session.isOtherAudioPlaying && !windowPauseOutput.isEmpty && windowPauseOutput == windowPlaybackOutput
        let stopped = !playing && !requestedPlay && !buffering && player.timeControlStatus == .paused &&
            player.rate == 0 && sound.rate == 0
        let identity = windowIdentity
        let current = player.currentTime().seconds
        let resume = windowPause.take(identity,now:.now,position:current,duration:duration,stopped:stopped,allowed:allowed)
        windowPauseOutput = []
        guard resume else { return }
        // Reuse the current player and its live clock. Do not seek back to
        // a saved position, override mute or turn up the user's volume.
        play()
    }
    var backgroundTarget:PlayerBackgroundChoices.Target? {
        guard !audioOnly,let library,library.activeVideo === self,
              historyScope == library.historyScope,owner == library.account?.id else { return nil }
        return PlayerBackgroundChoices.Target(source,scope:historyScope)
    }
    var temporaryBackground:Bool? { backgroundChoices.selection(for:backgroundTarget) }
    func sessionExit(_ behavior:PlaybackExitBehavior) -> PlaybackExitBehavior {
        guard let choice = temporaryBackground else { return behavior }
        let mode = UserDefaults.standard.integer(forKey:PlaybackExitBehavior.modeKey)
        return behavior.applyingBackground(choice,storedMode:MiniPlayerMode(rawValue:mode) ?? .off)
    }
    func changeBackground(_ enabled:Bool?,for target:PlayerBackgroundChoices.Target) {
        guard ready,!busy,error == nil,backgroundTarget == target,library?.privacy.locked == false,
              !inPictureInPicture,!requestingPicture else { return }
        discardWindowPause()
        backgroundChoices.select(enabled,for:target)
        applyExitBehavior(.read(),backgrounded:playbackWindow == .background)
    }

    // A detached or pending manual PiP request owns both tracks until AVKit
    // resolves it. Never force a play command when preferences change.
    func applyExitBehavior(_ behavior:PlaybackExitBehavior,backgrounded:Bool = false) {
        let keep = sessionExit(behavior).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture)
        if backgrounded,PlaybackExitBehavior.shouldPauseOnBackground(
            buffering:busy || buffering || pendingSeek != nil || player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            keep:keep,active:playing || requestedPlay || player.rate != 0 || sound.rate != 0 ||
                bluetoothResume.pending || interruption.active || audioHandoff != nil || foldOwner != nil) {
            // The window notification can precede the vertical pager's
            // inactive event. Both paths must capture the same intent once.
            if portraitPager { suspendPortraitPlayback() }
            else { pause() }
        }
        for track in [player,sound] {
            track.audiovisualBackgroundPlaybackPolicy = keep ? .continuesIfPossible : .pauses
        }
        // The audio companion must not hold the display awake. A visible
        // window or PiP retains normal video behavior, even without focus.
        player.preventsDisplaySleepDuringVideoPlayback = playbackWindow.keepScreenOn(
            audioOnly:audioOnly,departing:backgrounded)
        sound.preventsDisplaySleepDuringVideoPlayback = false
    }

    func explainPictureDelay() {
        guard validPictureOwner,!requestingPicture,!inPictureInPicture,library?.showLogin == false else { return }
        if interruption.active || audioHandoff != nil || bluetoothResume.pending || manualAudio != nil {
            pictureFailure = "请先确认声音输出和播放状态，再开启画中画"
        } else if preparingSelection || storySwitching || checkingMP4 || awaitingPartOutput {
            pictureFailure = "正在切换播放内容，请稍后再开启画中画"
        } else if interacting || dragPreview != nil || bulletScrubbing || heldRate.pressing {
            pictureFailure = "请先结束当前手势，再开启画中画"
        } else {
            pictureFailure = "画中画暂时不可用，请稍后重试，或在播放菜单选择应用内小窗"
        }
    }
    func requestPicture() {
        guard canRequestPicture,pictureDriver == nil,let startup = pictureStartup else {
            explainPictureDelay()
            return
        }
        guard let display,display.player === player,display.viewIfLoaded?.window != nil else {
            pictureFailure = "当前窗口暂时不能启动画中画，请返回播放页重试"
            return
        }
        discardWindowPause()
        pictureFailure = nil
        let request = PictureLaunch.Preparation(startup:startup,stage:pictureStage)
        picturePreparation = request
        requestingPicture = true
        applyExitBehavior(.read())
        // Keep the existing renderer on screen until the original host
        // confirms its first frame and any outstanding track change.
        pictureWait = Task { @MainActor [weak self,weak display] in
            for attempt in 0...80 {
                guard !Task.isCancelled,let self,self.picturePreparation?.id == request.id else { return }
                guard let display,self.ownsDisplay(display),display.player === self.player,
                      display.viewIfLoaded?.window != nil,self.pictureStartup == request.startup else {
                    self.retirePreparation(request.id)
                    return
                }
                let stage = self.pictureStage
                if self.picturePreparation?.stage != stage { self.picturePreparation?.stage = stage }
                if stage == .system {
                    guard let driver = SystemPicture(engine:self,host:display,request:request) else {
                        self.retirePreparation(request.id,error:"当前画面无法开启画中画，请稍后重试")
                        return
                    }
                    self.pictureWait = nil
                    self.pictureDriver = driver
                    driver.start()
                    return
                }
                if attempt == 80 {
                    self.retirePreparation(request.id,error:stage.label + "，暂未开启画中画，请稍后重试")
                    return
                }
                do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
            }
        }
    }
    func cancelPreparingPicture(_ id:UUID) {
        guard picturePreparation?.cancellable(by:id) == true else { return }
        retirePreparation(id)
    }
    private func retirePreparation(_ id:UUID,error:String? = nil) {
        guard requestingPicture,let request = picturePreparation,request.id == id else { return }
        let current = request.startup == pictureStartup
        endPictureOwnership()
        guard validPictureOwner else { return }
        applyPictureExit(failed:current && error != nil,discarded:!current)
        if current,let error { pictureFailure = error }
    }
    // The explicit layer can fail before willStart, or lose its video
    // item partway through startup. It never cancels a running window.
    func cancelPictureRequest(_ driver:SystemPicture,failed:Bool) {
        guard driver === pictureDriver,requestingPicture else { return }
        endPictureOwnership()
        if validPictureOwner { applyPictureExit(failed:failed,discarded:!failed) }
    }
    private func applyPictureExit(failed:Bool,discarded:Bool) {
        // Only a failure of the current launch may pause a background pair.
        // A superseded callback just removes its temporary policy override.
        let away = playbackWindow == .background
        let behavior = sessionExit(.read())
        let pauseForFailure = PictureReturn.pauseAfterFailure(backgrounded:away,
            background:behavior.background,stop:behavior == .stop)
        applyExitBehavior(.read(),backgrounded:!discarded && (failed ? pauseForFailure : away))
        if failed { pictureFailure = "系统未能启动画中画，请检查系统设置，或改用应用内小窗" }
    }
    private func pictureAction(_ event:PictureHandoff.Event,_ controller:AVPlayerViewController,
                               claim:UUID,driver:SystemPicture?) -> PictureHandoff.Action {
        guard inPictureInPicture,driver === pictureDriver,let session = library?.pictureOwner,
              session.controller === controller,session.delegate.engine === self else { return .ignore }
        let output = controller.player === player && controller.delegate === session.delegate ? pictureLaunch : nil
        return session.handoff.action(event,claim:claim,pending:requestingPicture,current:output)
    }
    func pictureEvent(_ event:PictureHandoff.Event,_ controller:AVPlayerViewController,
                      claim:UUID,driver:SystemPicture? = nil) {
        switch pictureAction(event,controller,claim:claim,driver:driver) {
        case .activate:
            picturePreparation = nil
            requestingPicture = false
            clearScreenMove()
        case .finish:
            finishPicture(controller,failed:event == .failed && driver != nil)
        case .discard:
            endPictureOwnership()
            if validPictureOwner { applyPictureExit(failed:false,discarded:true) }
        case .ignore,.restore:break
        }
    }
    private var retainedPictureDetail:UUID? {
        guard inPictureInPicture,validPictureOwner,let library,library.mini == nil,!library.showLogin,
              let session = library.pictureOwner,session.delegate.engine === self,
              session.controller.delegate === session.delegate,let detail = seat.detail,
              library.resumedVideo == nil || library.resumedVideo?.id == detail,
              session.handoff.ownsRemountedDetail(original:session.detail,current:detail,
                  samePlayer:session.controller.player === player,starting:requestingPicture) else { return nil }
        return detail
    }
    private var retainedPictureMini:UUID? {
        guard inPictureInPicture,validPictureOwner,let library,let mini = library.mini,
              mini.engine === self,mini.current(library),let session = library.pictureOwner,
              session.delegate.engine === self,
              session.handoff.ownsMini(current:mini.id,floating:seat.floating,
                  presentingDetail:seat.detail != nil || library.resumedVideo != nil) else { return nil }
        return mini.id
    }
    private func pictureTarget(_ controller:AVPlayerViewController,
                               host:PictureHandoff.Destination.Host) -> PictureHandoff.Destination? {
        guard validPictureOwner,let library,!library.showLogin,
              let session = library.pictureOwner,session.controller === controller,
              session.delegate.engine === self,controller.delegate === session.delegate,
              controller.player === player,player.currentItem != nil,!requestingPicture,inPictureInPicture,
              let scope = historyScope,let source else { return nil }
        let output = PictureLaunch(session:iteration,pair:failurePair)
        switch host {
        case .mini(let id):
            guard retainedPictureMini == id else { return nil }
            return .init(claim:session.handoff.id,host:host,output:output,media:source.key,scope:scope)
        case .detail(let id):
            guard library.mini == nil,session.handoff.mini == nil else { return nil }
            return .init(claim:session.handoff.id,detail:id,output:output,media:source.key,scope:scope)
        }
    }
    private func pictureHostAttached(_ original:AVPlayerViewController,allowOriginal:Bool) -> Bool {
        guard let host = display,host.player === player,
              (host.delegate as? NativePlayer.Coordinator)?.engine === self,
              let scene = host.viewIfLoaded?.window?.windowScene,scene.activationState != .unattached,
              let library else { return false }
        if let restored = library.resumedVideo,restored.session.engine === self {
            guard restored.id == seat.detail,
                  library.miniWindows.presents(restored.session.id,in:scene.session.persistentIdentifier) else { return false }
        } else if let mini = library.mini,mini.engine === self {
            guard library.miniWindows.presents(mini.id,in:scene.session.persistentIdentifier) else { return false }
        }
        return host !== original || (allowOriginal && !detachedPicture)
    }
    func movePictureRestore(_ old:MiniResume,to next:MiniResume) -> Bool {
        guard let library,library.resumedVideo?.id == old.id,seat.detail == old.id,
              old.session.engine === self,next.session.id == old.session.id,
              let owner = library.pictureOwner,owner.delegate.engine === self,
              old.pictureClaim == owner.handoff.id,next.pictureClaim == owner.handoff.id,
              let current = pictureTarget(owner.controller,host:.detail(old.id)) else { return false }
        if var request = pictureRequest {
            guard request.move(from:old.id,to:next.id,current:current) else { return false }
            pictureRequest = request
        }
        // Do not let the former scene satisfy the new window's attachment
        // check, including an in-place root replacement in the same scene.
        if display !== owner.controller { display = nil }
        return true
    }
    func restorePicture(_ controller:AVPlayerViewController,claim:UUID,driver:SystemPicture? = nil,
                        completion:@escaping (Bool) -> Void) {
        guard pictureAction(.restore,controller,claim:claim,driver:driver) == .restore,
              pictureDestination == nil,let library,let scope = historyScope,let source else { completion(false); return }
        if let mini = library.pictureOwner?.handoff.mini {
            guard let target = pictureTarget(controller,host:.mini(mini)) else { completion(false); return }
            if pictureHostAttached(controller,allowOriginal:true) { completion(true); return }
            // The card can be remounting during a scene transition. It still
            // owns the player. Never open a new detail or replay its asset.
            waitForPictureHost(controller,target:target,completion:completion)
            return
        }
        // Resizing a window can rebuild the local controller while AVKit
        // continues to own the original. A restore goes to that same detail,
        // not a second navigation or a newly created playback session.
        if let mounted = display,mounted !== controller,let detail = retainedPictureDetail,
           let target = pictureTarget(controller,host:.detail(detail)) {
            if pictureHostAttached(controller,allowOriginal:false) { completion(true); return }
            waitForPictureHost(controller,target:target,completion:completion)
            return
        }
        let visible = display === controller && pictureHostAttached(controller,allowOriginal:true)
        let sameDetail = library.resumedVideo == nil || library.resumedVideo?.id == seat.detail
        let authorized = validPictureOwner && !library.showLogin && library.mini == nil && sameDetail
        let current = display === controller && controller.player === player &&
            controller.delegate === library.pictureOwner?.delegate
        let result = PictureReturn.target(current:current,authorized:authorized,attached:visible,
            restoring:restoringID != nil,otherPresentation:!detachedPicture || library.resumedVideo != nil || library.mini != nil)
        switch result {
        case .refuse: completion(false)
        case .keep: completion(true)
        case .rebuild:
            let session = MiniSession(engine:self,scope:scope)
            let destination = MiniResume(session:session,media:source,expanded:false,pictureClaim:claim)
            let token = destination.id
            guard let target = pictureTarget(controller,host:.detail(token)) else { completion(false); return }
            seat.enter(token)
            waitForPictureHost(controller,target:target,completion:completion)
            library.resumedVideo = destination
        }
    }
    // AVKit expects exactly one reply. A successful reply requires the
    // requested host to be attached with the same output and account.
    private func waitForPictureHost(_ controller:AVPlayerViewController,target:PictureHandoff.Destination,
                                    completion:@escaping (Bool) -> Void) {
        let initial = PictureRestoreRequest(target)
        pictureRequest = initial
        let reply = initial.id
        pictureRestore = Task { @MainActor [weak self] in
            var success = false
            defer {
                if let self,self.pictureRequest?.id == reply {
                    self.finishPictureRestore(success:success)
                }
                completion(success)
            }
            for _ in 0..<60 {
                guard let self,!Task.isCancelled,let pending = self.pictureRequest,
                      pending.matches(self.pictureTarget(controller,host:pending.target.host),reply:reply) else { return }
                let target = pending.target
                if let token = target.detail,token != self.retainedPictureDetail {
                    guard self.seat.detail == token,let page = self.library?.resumedVideo,page.id == token,
                          page.pictureClaim == target.claim,page.session.engine === self else { return }
                }
                if self.pictureHostAttached(controller,allowOriginal:target.detail == nil) {
                    success = true
                    return
                }
                do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
            }
        }
    }
    private func finishPictureRestore(success:Bool) {
        guard let target = pictureDestination else { return }
        pictureRequest = nil
        pictureRestore = nil
        guard !success,let token = target.detail,let library,let page = library.resumedVideo,
              page.id == token,page.session.engine === self,page.pictureClaim == target.claim else { return }
        // An already attached detail keeps its output through a track swap.
        // An old window or an incoming listener cannot inherit that exception.
        if seat.detail == token,validPictureOwner,let original = library.pictureOwner?.controller,
           pictureHostAttached(original,allowOriginal:false) { return }
        library.resumedVideo = nil
        if seat.detail == token { _ = seat.leave(token,to:nil) }
    }
    func ownsDisplay(_ controller:AVPlayerViewController?) -> Bool {
        controller != nil && controller === display
    }
    var supportsMini:Bool {
        guard let library,let source else { return false }
        return ready && !busy && !audioOnly && !live && !usingProjection && !player.isExternalPlaybackActive &&
            error == nil && !inPictureInPicture && !requestingPicture && !controlsLocked && !storySwitching && story == nil &&
            storyPrompt == nil && source.interactive != true && library.activeVideo === self &&
            historyScope == library.historyScope && owner == library.account?.id && !library.privacy.locked
    }
    func transferToMini(from token:UUID,explicit:Bool,navigating:Bool,host:UUID? = nil) -> Bool {
        guard let library,library.mini == nil,let scope = historyScope else { return false }
        guard sessionExit(.read()).allowsMini(active:supportsMini,navigating:navigating,
                                              explicit:explicit) else { return false }
        let session = MiniSession(engine:self,scope:scope,scene:library.miniWindows.scene(host))
        guard seat.leave(token,to:session.id) else { return false }
        releaseBulletScrub()
        discardWindowPause()
        invalidateFoldPause()
        interacting = false
        dragPreview = nil
        resetZoom()
        library.mini = session
        return true
    }
    func bindDisplay(_ controller:AVPlayerViewController,mini:Bool = false) {
        #if DEBUG && targetEnvironment(simulator)
        miniDisplay = mini
        #endif
        guard display !== controller else {
            if library?.pictureOwner?.controller === controller { detachedPicture = false }
            return
        }
        if (mini && retainedPictureMini != nil) ||
           (!mini && retainedPictureDetail != nil && controller.player === player &&
            (controller.delegate as? NativePlayer.Coordinator)?.engine === self) {
            // SwiftUI may attach the replacement card before dismantling the
            // old one. AVKit still sends stop and restore to the original.
            detachedPicture = true
        } else if restoringID == nil { endPictureOwnership() }
        display = controller
        surfaceWatch = SurfaceWatch()
        // A new AVKit host must not inherit the previous host's transform cache.
        if zoomScale != 1 || zoomPanX != 0 || zoomPanY != 0 { resetZoom() }
        else { applyFrame(force:true) }
    }
    func beginPicture(_ controller:AVPlayerViewController,delegate:NativePlayer.Coordinator,
                      driver:SystemPicture? = nil) -> UUID? {
        guard controller === display,controller.player === player,controller.delegate === delegate,
              delegate.engine === self,driver === pictureDriver,requestingPicture == (driver != nil),
              let launch = pictureLaunch,!inPictureInPicture,let library else { return nil }
        if let floating = seat.floating {
            guard let mini = library.mini,mini.id == floating,mini.engine === self,
                  mini.current(library),library.resumedVideo == nil else { return nil }
        }
        discardWindowPause()
        if let previous = library.pictureOwner,previous.delegate.engine !== self {
            previous.delegate.engine.stop()
        }
        clearScreenMove()
        releaseBulletScrub()
        miniPictureScene = controller.viewIfLoaded?.window?.windowScene
        let handoff = PictureHandoff(launch:launch,mini:seat.floating)
        library.pictureOwner = PictureSession(controller:controller,delegate:delegate,handoff:handoff,detail:seat.detail)
        requestingPicture = true
        inPictureInPicture = true
        applyExitBehavior(.read())
        invalidateFoldPause()
        controlsLocked = false
        resetZoom()
        surfaceWatch = SurfaceWatch()
        return handoff.id
    }
    private func endPictureOwnership() {
        pictureWait?.cancel()
        pictureWait = nil
        picturePreparation = nil
        pictureRestore?.cancel()
        finishPictureRestore(success:false)
        pictureDriver?.discard()
        pictureDriver = nil
        requestingPicture = false
        if let session = library?.pictureOwner,session.delegate.engine === self {
            session.delegate.clearNativePicture(session.controller,claim:session.handoff.id)
            if detachedPicture {
                session.controller.delegate = nil
                if session.controller !== display { session.controller.player = nil }
            }
            library?.pictureOwner = nil
        }
        detachedPicture = false
        inPictureInPicture = false
    }
    private func finishPicture(_ controller:AVPlayerViewController,failed:Bool) {
        let ownerGone = detachedPicture && (display == nil || controller === display)
        let current = validPictureOwner && controller.player === player
        let keepMini = retainedPictureMini != nil
        // AVKit may send didStop after the reply but before the new scene
        // has remounted its controller. That detail already owns playback.
        var keepDetail = false
        if let library,let page = library.resumedVideo,let host = library.miniWindows.owner {
            let owned = PictureReturn.ownsRestoredDetail(samePlayer:page.session.engine === self,
                seat:seat.detail,detail:page.id,claim:page.pictureClaim)
            keepDetail = PictureReturn.retainAfterStop(owned:owned,pending:pictureRequest != nil,
                claim:page.pictureClaim,activeClaim:library.pictureOwner?.handoff.id,
                routed:library.miniWindows.owns(host,session:page.session.id))
        }
        if ownerGone && (keepMini || keepDetail) { display = nil }
        endPictureOwnership()
        guard current else { return }
        surfaceWatch = SurfaceWatch()
        if ownerGone && !keepMini && !keepDetail {
            display = nil
            stop()
        } else {
            applyPictureExit(failed:failed,discarded:false)
            applyFrame(force:true)
        }
    }
    func unbindDisplay(_ controller:AVPlayerViewController) {
        guard controller === display else { return }
        if inPictureInPicture,let original = library?.pictureOwner,original.delegate.engine === self {
            // Releasing a remounted host must leave the original callback
            // endpoint available for a later system restore.
            display = original.controller
            detachedPicture = true
            return
        }
        if requestingPicture { endPictureOwnership() }
        display = nil
        surfaceWatch = SurfaceWatch()
    }
    private weak var library: Library?
    private var streams: Streams?
    private var hasHDPlaybackAccess = false
    @ObservationIgnored private let vibration = OfficialVibrationPlayer()
    @ObservationIgnored private var vibrationFallback:URL?

    private func syncVibration() {
        guard streams?.vibrationFile != nil || vibrationFallback != nil || vibration.source != nil else { return }
        guard let media = source,!live,!offline,!audioOnly,media.episode == 0,
              let library,let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked,OfficialVibration.allowed(.standard),
              let target = OfficialVibration.Source(bv:media.bv,cid:media.cid,
                  primary:streams?.vibrationFile,fallback:vibrationFallback) else {
            if vibration.source != nil { vibration.clear() }
            return
        }
        guard vibration.source != target else { return }
        let token = iteration
        vibration.load(target,position:{ [weak self] in
            guard let self,self.iteration == token,self.source?.bv == target.bv,self.source?.cid == target.cid,
                  let current = self.library,historyScope.accepts(current.historyScope,loggedIn:current.account?.id),
                  !current.privacy.locked,self.displacedIntent == nil else { return nil }
            return self.vibrationPosition()
        },notify:{ [weak self] in
            self?.showFeedback(.message("已启用官方振动轨","waveform"))
        })
    }

    private func vibrationPosition() -> Int? {
        guard UIApplication.shared.applicationState == .active,ready,firstFrame,error == nil,
              pendingSeek == nil,!usingProjection,!inPictureInPicture,!player.isExternalPlaybackActive,
              player.rate > 0,player.timeControlStatus == .playing,player.currentItem?.status == .readyToPlay
        else { return nil }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite,seconds >= 0 else { return nil }
        return Int(exactly:(seconds*1000).rounded(.down))
    }
    @ObservationIgnored private var tierWork:Task<Void,Never>?
    @ObservationIgnored private var loadingQualityTiers:UUID?
    @ObservationIgnored private var initialQualityCheck:(pair:UUID,response:UUID,target:Int,limited:Bool)?
    @ObservationIgnored private var tierRequestWork:Task<Void,Never>?
    private var tierRequest:AdaptiveVideoPolicy.TierRead?
    var pendingTier:AdaptiveVideoPolicy.TierRead? {
        guard let tierRequest,tierRequest.owns(tierRequest.id,pair:logPair,response:streams?.response) else { return nil }
        return tierRequest
    }
    func stopFetchingTier(_ token:UUID) {
        guard let tierRequest,tierRequest.owns(token,pair:logPair,response:streams?.response) else { return }
        cancelTierRequest()
        showFeedback(.message("已取消获取，保留当前画质","xmark.circle"))
    }
    private func cancelPremiumStart() {
        premiumStart = nil
        premiumWork?.cancel()
        premiumWork = nil
    }
    private func cancelTierRequest() {
        cancelPremiumStart()
        if tierRequest != nil,upgrade != nil { cancelUpgrade() }
        tierRequestWork?.cancel()
        tierRequestWork = nil
        if tierRequest != nil { tierRequest = nil }
    }
    // The pending start is owned by the installed pair. Taking it before
    // the first await means a later tick cannot start a duplicate lookup.
    private final class PremiumStart {
        let visit,pair,response,output:UUID
        let revision:Int
        let scope:HistoryScope
        let voice:String
        let network = NWPathMonitor()
        let began = ProcessInfo.processInfo.systemUptime
        init(visit:UUID,pair:UUID,response:UUID,output:UUID,revision:Int,scope:HistoryScope,voice:String) {
            self.visit = visit
            self.pair = pair
            self.response = response
            self.output = output
            self.revision = revision
            self.scope = scope
            self.voice = voice
            network.start(queue:DispatchQueue.global(qos:.utility))
        }
        deinit { network.cancel() }
    }
    @ObservationIgnored private var premiumStart:PremiumStart?
    @ObservationIgnored private var premiumWork:Task<Void,Never>?
    @ObservationIgnored private var pendingPremium:UUID?

    private func premiumCandidates(_ streams:Streams) -> [Int] {
        let hdr = AVPlayer.eligibleForHDRPlayback
        return AdaptiveVideoPolicy.PremiumStart.candidates(advertised:streams.advertised,
            hdr:hdr,dolby:hdr && AVPlayer.availableHDRModes.contains(.dolbyVision) && VideoCodec.available.contains(.dolby))
    }
    private func allowsPremium(_ start:PremiumStart) -> Bool {
        let path = start.network.currentPath
        guard start.visit == iteration,start.pair == logPair,ownsTrackOutput(start.output),
              start.scope == historyScope,start.response == streams?.response,start.voice == language,
              path.status == .satisfied,Self.playbackConnection(path).canReusePreheat,
              library?.account?.activeVIP == true,hasHDPlaybackAccess,
              UserDefaults.standard.bool(forKey:PlaybackQualityMode.autoKey),
              PlaybackQualityMode.saver() != .always,effectiveVideoMode.locked == nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,!sleepDeadlinePassed,
              AdaptiveVideoPolicy.PremiumStart.withinWindow(start:start.began,now:ProcessInfo.processInfo.systemUptime)
        else { return false }
        return true
    }
    private func considerPremiumStart(_ main:AVPlayerItem) {
        guard let start = premiumStart else { return }
        guard AdaptiveVideoPolicy.PremiumStart.withinWindow(start:start.began,now:ProcessInfo.processInfo.systemUptime),
              start.pair == logPair,ownsTrackOutput(start.output) else { premiumStart = nil; return }
        guard canAdaptVideo(main),canRequestTier,loadingQualityTiers == nil,tierRequest == nil,
              upgrade == nil,player.timeControlStatus == .playing,sound.timeControlStatus == .playing,
              Self.forward(main) >= 4 * Double(rate),let item = source,let original = currentVideo,
              let directory = streams else { return }
        premiumStart = nil
        guard allowsPremium(start) else { return }
        let targets = premiumCandidates(directory)
        guard !targets.isEmpty else { return }
        let seek = seekRevision,preference = codecs.preference(.playback())
        premiumWork = Task { @MainActor [weak self,weak main] in
            defer { if !Task.isCancelled { self?.premiumWork = nil } }
            guard let self,let main else { return }
            func ownsStart() -> Bool {
                !Task.isCancelled && self.allowsPremium(start) && self.canRequestTier &&
                    self.source?.bv == item.bv && self.source?.cid == item.cid &&
                    self.currentVideo == original && self.canAdaptVideo(main) &&
                    self.tierRequest == nil && self.upgrade == nil && self.seekRevision == seek &&
                    self.player.timeControlStatus == .playing && self.sound.timeControlStatus == .playing
            }
            for id in targets {
                guard await Service.shared.hasHDPlaybackAccess(scope:start.scope,revision:start.revision),
                      ownsStart(),let current = self.streams,self.premiumCandidates(current).contains(id)
                else { return }
                if self.codecs.exact(current,id) == nil {
                    if current.receivedQualities.contains(id) { continue }
                    do {
                        let result = try await Service.shared.fetchVideoTier(item,quality:id,language:start.voice,
                            scope:start.scope,revision:start.revision,preference:preference,automaticHDR:true)
                        guard await Service.shared.playbackRevision == start.revision,ownsStart(),
                              let latest = self.streams else { return }
                        guard let merged = self.codecs.directory(latest.addingVideos(result)) else { return }
                        self.streams = merged
                    } catch { return }
                }
                guard let latest = self.streams,let target = self.codecs.exact(latest,id),target.id == id,
                      self.automaticVideo?.rejected.contains(target) != true else { continue }
                // Never substitute a lower SDR result or reopen the old item
                // if a speculative decoder cannot be prepared in time.
                guard ownsStart(),self.premiumCandidates(latest).contains(id) else { return }
                self.automaticVideo?.interrupt()
                _ = self.prepareUpgrade(target,from:original,streams:latest,explicit:false,premium:start)
                return
            }
        }
    }

    private var positioningForTier:Bool {
        queuedAudioPause || AdaptiveVideoPolicy.TierRead.positioning(dragging:bulletScrubbing || interacting,
            preview:dragPreview != nil,video:pendingSeek != nil,audio:audioSeek != nil)
    }
    private var canRetainTier:Bool {
        guard !usesEditedSource else { return false }
        guard let source,let scope = historyScope,source.episode == 0,
              source.kind == .video,source.interactive != true,source.cid > 0,source.bv.hasPrefix("BV"),
              !live,!offline,!audioOnly,!usingProjection,!checkingMP4,!compatible,!storySwitching,
              storyPrompt == nil,!controlsLocked,!changingLanguage,!dlna.busy,!dlna.active,
              !player.isExternalPlaybackActive,!busy,ready,choosingCDN == nil,trackChangeContext,
              !sleepDeadlinePassed,audioHandoff == nil,
              !awaitingSound,reportedDenial == nil,error == nil,recoveryHint == nil,
              let library,library.activeVideo === self,scope == library.historyScope,
              owner == library.account?.id,!library.privacy.locked,!library.showLogin,
              currentVideo != nil,player.currentItem?.status == .readyToPlay else { return false }
        return language.isEmpty || Translation.valid(language)
    }
    private var canRequestTier:Bool {
        (historyScope?.primary ?? 0) > 0 && canRetainTier && !positioningForTier
    }
    private func requestTier(_ row:Streams.QualityOption,pair:UUID) {
        guard row.requestable,canRequestTier,let source,let scope = historyScope,
              let original = streams,original.response == row.response,original.advertised.contains(row.id),
              !original.receivedQualities.contains(row.id),let current = currentVideo,
              pair == logPair,UIApplication.shared.applicationState == .active,
              tierRequest?.quality != row.id else { return }
        selectionChanged()
        cancelTierRequest()
        cancelUpgrade()
        automaticVideo?.interrupt()
        let request = AdaptiveVideoPolicy.TierRead(pair:pair,response:row.response,quality:row.id)
        let ticket = request.id,visit = iteration,route = trackOutput
        let began = ProcessInfo.processInfo.systemUptime
        let voice = language,preference = codecs.preference(.playback())
        tierRequest = request
        showFeedback(.message("正在获取 " + row.name,"arrow.down.circle"))
        tierRequestWork = Task { @MainActor [weak self] in
            defer {
                if let self,self.tierRequest?.id == ticket {
                    self.tierRequest = nil
                    self.tierRequestWork = nil
                }
            }
            func owns(_ player:Transport) -> Bool {
                guard !Task.isCancelled,player.tierRequest?.id == ticket,player.canRetainTier,
                      player.iteration == visit,player.logPair == pair,player.historyScope == scope,
                      player.source?.key == source.key,player.source?.bv == source.bv,player.source?.cid == source.cid,
                      player.streams?.response == row.response,player.currentVideo == current,
                      player.language == voice,player.ownsTrackOutput(route),
                      UIApplication.shared.applicationState == .active else { return false }
                return player.qualityMenu.contains { $0.id == row.id && $0.selectable }
            }
            do {
                let version = await Service.shared.playbackRevision
                guard let self,owns(self) else { return }
                let probe = NWPathMonitor()
                defer { probe.cancel() }
                _ = await self.startupNetwork(probe)
                func link() -> PlaybackQualityMode.Connection? {
                    let path = probe.currentPath
                    return path.status == .satisfied ? Self.playbackConnection(path) : nil
                }
                var lookup = AdaptiveVideoPolicy.TrackLookup(began:began)
                var issued = false
                var available:Streams?
                read: while owns(self) {
                    let now = ProcessInfo.processInfo.systemUptime
                    switch lookup.step(link(),target:row.id,now:now) {
                    case .expired: throw Failure("获取画质地址超时")
                    case .unstable: throw Failure("网络多次变化，请稍后重新选择画质")
                    case .wait:
                        if self.tierRequest?.stage != .offline { self.tierRequest?.stage = .offline }
                        try await Task.sleep(for:.milliseconds(120))
                        continue
                    case .prepare:
                        if self.positioningForTier {
                            if self.tierRequest?.stage != .positioning { self.tierRequest?.stage = .positioning }
                            try await Task.sleep(for:.milliseconds(50))
                            continue
                        }
                        // The manifest can remain here across repeated drags
                        // but never across a changed account or network. Keep
                        // the original deadline and reconnect allowance.
                        if self.tierRequest?.stage == .positioning {
                            guard await Service.shared.playbackRevision == version else { throw CancellationError() }
                            guard owns(self) else { return }
                            if self.positioningForTier || !lookup.permitsInstall(link(),target:row.id,
                                now:ProcessInfo.processInfo.systemUptime) { continue }
                        }
                        break read
                    case .load: break
                    }
                    guard let limit = lookup.remaining(at:now) else { throw Failure("获取画质地址超时") }
                    self.tierRequest?.stage = issued ? .reconnecting : .requesting
                    issued = true
                    available = nil
                    do {
                        available = try await withThrowingTaskGroup(of:Streams.self) { group in
                            group.addTask {
                                try await Service.shared.fetchVideoTier(source,quality:row.id,language:voice,
                                    scope:scope,revision:version,preference:preference)
                            }
                            group.addTask {
                                try await Task.sleep(for:.milliseconds(limit))
                                throw Failure("获取画质地址超时")
                            }
                            defer { group.cancelAll() }
                            guard let result = try await group.next() else { throw CancellationError() }
                            return result
                        }
                    } catch {
                        guard owns(self) else { return }
                        if lookup.retry(error as NSError,on:link(),now:ProcessInfo.processInfo.systemUptime) { continue }
                        throw error
                    }
                    guard owns(self) else { return }
                    guard await Service.shared.playbackRevision == version else { throw CancellationError() }
                    // A valid response with only lower tiers is final. Do
                    // not treat an unavailable representation as a path loss.
                    if available?.receivedQualities.contains(row.id) != true {
                        throw Failure("平台本次没有提供所选画质")
                    }
                    lookup.received(at:ProcessInfo.processInfo.systemUptime)
                }
                guard owns(self),let latest = self.streams,let result = available else { return }
                // An optional directory lookup might have arrived during
                // this request. Merge into that result, keeping the earlier
                // audio track and the strictest cast and clip permissions.
                self.tierWork?.cancel()
                self.loadingQualityTiers = nil
                guard let merged = self.codecs.directory(latest.addingVideos(result)) else { return }
                self.streams = merged
                guard self.codecs.exact(merged,row.id) != nil else {
                    self.notice = result.receivedQualities.contains(row.id) ?
                        "设备不支持所选画质的编码，已保留原画质" : "平台本次没有提供所选画质，已保留原画质"
                    return
                }
                self.tierRequest = nil
                self.tierRequestWork = nil
                self.changeQuality(row.id)
            } catch is CancellationError {
                if let self,owns(self) { self.notice = "画质获取中断，已保留原画质，请重新选择" }
            }
            catch {
                guard let self,owns(self) else { return }
                self.notice = (error as? Failure).map { $0.message + "，已保留原画质" } ??
                    "画质获取失败，已保留原画质，请稍后重试"
            }
        }
    }
    var qualityMenu:[Streams.QualityOption] {
        guard let streams,let library,owner == library.account?.id,!library.privacy.locked,
              !offline,!live,!compatible,!usingProjection,!checkingMP4,!audioOnly else { return [] }
        var options = streams.qualityMenu(codecs:codecs,loggedIn:library.account != nil,
                                          vip:library.account?.activeVIP,offerLookup:canRequestTier ||
                                              (tierRequest != nil && library.account != nil && canRetainTier),
                                          hdAccess:hasHDPlaybackAccess,hdrOutput:AVPlayer.eligibleForHDRPlayback)
        if automaticMenuCap != nil {
            options.insert(.init(id:0,response:streams.response,name:"自动（本次播放）",reason:nil),at:0)
        }
        return options
    }
    func qualitySelected(_ row:Streams.QualityOption) -> Bool {
        !usesEditedSource && row.response == streams?.response && row.id == (hasAdaptiveChoices ? 0 : quality)
    }
    func selectQuality(_ item:Streams.QualityOption,pair:UUID?) {
        guard let pair,let activePair = logPair,item.selectable,let streams,streams.response == item.response,!interruption.active,
              let library,library.activeVideo === self,historyScope == library.historyScope,
              !library.showLogin else { return }
        if !partPhase.mayChangeTracks {
            if pair == activePair { _ = allowPartTrackChange() }
            return
        }
        if changingLanguage || confirmingLanguage {
            if pair == activePair { showFeedback(.message("正在切换配音，请稍后选择画质","clock")) }
            return
        }
        guard qualityMenu.contains(item) else { return }
        if usesEditedSource {
            guard pair == activePair,sourceEditorOwner != nil,!item.requestable else { return }
            if item.id == 0,let cap = automaticMenuCap {
                setVideoMode(.automatic(cap:cap,explicit:true))
                restoreEditedSource(failed:false)
            } else if item.id == quality {
                setVideoMode(.manual(item.id))
                restoreEditedSource(failed:false)
            } else {
                changeQuality(item.id,receiver:nil,allowStandby:false)
            }
            return
        }
        if item.requestable {
            guard pair == activePair else { return }
            requestTier(item,pair:pair)
            return
        }
        if item.id > 0,let session = automaticVideo,let transition = session.transition {
            takeOverQuality(item.id,streams:streams,menu:pair,pair:activePair,session:session,transition:transition)
            return
        }
        guard pair == activePair else { return }
        cancelTierRequest()
        cancelUpgrade()
        if item.id == 0 {
            guard ready,!busy,!controlsLocked,!dlna.busy,!dlna.active,!storySwitching,
                  !changingLanguage,storyPrompt == nil,canStartTrackChange,error == nil,
                  let cap = automaticMenuCap else { return }
            if !hasAdaptiveChoices || effectiveVideoMode != .automatic(cap:cap,explicit:true) ||
               automaticVideo?.rejected.isEmpty == false {
                // A one-video opt-in does not change either global setting.
                setVideoMode(.automatic(cap:cap,explicit:true))
                initialQualityCheck = nil
            } else { selectionChanged() }
            showFeedback(.message("本次播放按网络和缓冲自动调整画质","checkmark.circle"))
            return
        }
        if item.id == quality {
            guard ready,!busy,!controlsLocked,!dlna.busy,!dlna.active,!storySwitching,
                  !changingLanguage,storyPrompt == nil else { return }
            if !canStartTrackChange {
                showFeedback(.message("正在切换清晰度","clock"))
            } else {
                let automatic = hasAdaptiveChoices
                setVideoMode(.manual(item.id))
                initialQualityCheck = nil
                showFeedback(.message(automatic ? "本次播放已锁定当前清晰度" : "已是当前清晰度","checkmark.circle"))
            }
            return
        }
        changeQuality(item.id)
    }
    func qualityTitle(_ code:Int) -> String {
        let label = Pai.quality[code] ?? String(code)
        return streams?.vipQualities.contains(code) == true ? label + " · 大会员" : label
    }
    private func updateTiers(_ original:Streams,quality:Int,item:Media,scope:HistoryScope,
                             revision:Int,preference:TrackPreference,voice:String? = nil) {
        let token = iteration
        tierWork?.cancel()
        loadingQualityTiers = original.response
        tierWork = Task { [weak self] in
            defer {
                if let self,self.iteration == token,self.loadingQualityTiers == original.response {
                    self.loadingQualityTiers = nil
                }
            }
            guard let richer = try? await original.enriched(at:quality,fetch:{ tier in
                if let voice {
                    return try await Service.shared.voiceTracks(for:item,quality:tier,language:voice,scope:scope,
                                                                 revision:revision,preference:preference)
                }
                return try await Service.shared.supplement(for:item,quality:tier,revision:revision,preference:preference)
            }) else { return }
            guard !Task.isCancelled,await Service.shared.playbackRevision == revision,let self,
                  self.iteration == token,self.source?.key == item.key,self.library?.historyScope == scope,
                  self.historyScope == scope,self.owner == self.library?.account?.id,
                  self.streams?.response == original.response,self.error == nil,
                  !self.compatible,!self.offline,!self.usingProjection,
                  richer.variants != original.variants || richer.advertised != original.advertised ||
                  richer.vipQualities != original.vipQualities || richer.loginQualities != original.loginQualities ||
                  richer.receivedQualities != original.receivedQualities || richer.castRestricted != original.castRestricted ||
                  richer.clipRestricted != original.clipRestricted || richer.vibrationFile != original.vibrationFile else { return }
            // Directory enrichment never replaces the installed track.
            // An eligible SDR start can consult this menu after first frame.
            if let usable = self.codecs.directory(richer) { self.streams = usable }
        }
    }
    private(set) var projectionQuality:Int?
    private(set) var compatible = false
    private(set) var checkingMP4 = false
    @ObservationIgnored private var mp4Work:Task<Void,Never>?
    @ObservationIgnored private var priorStreams:Streams?
    @ObservationIgnored private var priorQuality:Int = 0
    var canTryMP4:Bool {
        guard !usesEditedSource else { return false }
        guard loadIssue?.countsFailure != false,
              let source,let streams,!compatible,!checkingMP4,!usingProjection,!audioOnly,!storySwitching,
              !changingLanguage,storyPrompt == nil,language.isEmpty,!busy,owner == library?.account?.id,
              ready || error != nil,streams.isDash else { return false }
        return CompatiblePlayback.allowed(source,code:errorCode,offline:offline)
    }
    func switchToMP4() {
        guard canTryMP4,let media = source,let current = streams else { return }
        let from = player.currentItem
        let token = iteration
        let originalQuality = quality
        let wasReady = ready
        checkingMP4 = true
        mp4Work = Task { [weak self] in
            guard let self else { return }
            defer { if self.iteration == token { self.checkingMP4 = false } }
            do {
                let route = try await Service.shared.publicMP4(media,quality:originalQuality)
                try Task.checkCancellation()
                let track = route.select(originalQuality)
                let routes = self.missingMedia.preferred(track.urls)
                for url in routes {
                    guard self.iteration == token,self.player.currentItem === from,self.owner == self.library?.account?.id else { return }
                    let item = self.asset(url)
                    do {
                        guard try await item.asset.load(.isPlayable) else { continue }
                        let video = try await item.asset.loadTracks(withMediaType:.video)
                        let audio = try await item.asset.loadTracks(withMediaType:.audio)
                        guard !video.isEmpty,!audio.isEmpty else { continue }
                    } catch { try Task.checkCancellation(); continue }
                    try Task.checkCancellation()
                    guard self.iteration == token,self.player.currentItem === from,self.source?.key == media.key,
                          self.owner == self.library?.account?.id,self.ready == wasReady,!self.busy,
                          self.storyPrompt == nil,!self.usingProjection,self.language.isEmpty,!self.changingLanguage else { return }
                    self.samplePosition()
                    let position = self.ready ? self.clock : self.requestedTime
                    let resume = !self.ready || self.player.rate > 0 || self.buffering
                    self.priorStreams = current
                    self.priorQuality = originalQuality
                    self.compatible = true
                    self.streams = route
                    self.currentVideo = track
                    self.currentAudio = nil
                    self.audioHosts = []
                    self.audioHint = nil
                    self.backupVariants = []
                    self.videoHosts = Array(routes.drop(while:{ $0 != url }))
                    self.quality = track.id
                    self.errorCode = 0
                    self.recoveryHint = nil
                    self.discardFailedPlayers()
                    self.install(video:url,audio:nil,jump:position,autoplay:resume,prepared:item)
                    return
                }
                throw Failure("无法确认 MP4 同时包含画面和声音，已保留原线路")
            } catch {
                guard self.iteration == token,!Task.isCancelled else { return }
                self.notice = (error as? Failure)?.message ?? "暂时无法切换 MP4，已保留原线路"
            }
        }
    }
    func returnFromMP4() {
        guard compatible,let original = priorStreams,owner == library?.account?.id else { return }
        samplePosition()
        let position = ready ? clock : requestedTime
        let resume = !ready || player.rate > 0 || buffering
        streams = original
        compatible = false
        priorStreams = nil
        errorCode = 0
        recoveryHint = nil
        recovery = SourceRecovery()
        discardFailedPlayers()
        install(track:codecs.select(original,priorQuality),streams:original,jump:position,autoplay:resume)
    }
    @ObservationIgnored private var projectionExport:CachedExport?
    private var projectionRemote = ProjectionRemote()
    private var externalVideo:Bool { !audioOnly && player.isExternalPlaybackActive }
    private var externalReady:Bool {
        externalVideo && ready && !busy && player.allowsExternalPlayback && sound.currentItem == nil &&
            player.currentItem?.status == .readyToPlay && error == nil && !storySwitching && storyPrompt == nil &&
            !interruption.active && !controlsLocked && !changingLanguage
    }
    var projectionControlID:UUID? {
        let revision = projectionRemote.revision
        guard projectionRemote.accepts(revision,current:failurePair,external:externalReady),
              controlsThisSession,library?.privacy.locked == false else { return nil }
        return revision
    }
    var projectionSeekWindow:ClosedRange<Double>? { projectionRemote.window }
    private var permitsSystemRemote:Bool {
        projectionRemote.systemControls(dedicated:usingProjection,external:externalVideo,current:failurePair) &&
            (!externalVideo || externalReady)
    }
    private func externalWindow() -> ClosedRange<Double>? {
        guard externalReady,!live,let item = player.currentItem else { return nil }
        let intervals = item.seekableTimeRanges.map { value in
            let range = value.timeRangeValue
            return (range.start.seconds,range.duration.seconds)
        }
        return ProjectionRemote.bounds(clock:clock,duration:duration,live:live,ranges:intervals)
    }
    private func refreshProjectionRemote(routeChanged:Bool = false) {
        guard externalVideo || projectionRemote.active else { return }
        var next = projectionRemote
        next.observe(pair:externalReady ? failurePair : nil,changedRoute:routeChanged,window:externalWindow())
        guard next != projectionRemote else { return }
        let rebind = next.revision != projectionRemote.revision
        let changedSeek = (next.window == nil) != (projectionRemote.window == nil)
        projectionRemote = next
        guard controlsThisSession else { return }
        if rebind {
            // Each MPRemoteCommand handler captures this revision. Pending
            // work from a former receiver must not change local playback.
            releaseRemote()
            configureRemote()
        } else if changedSeek { updateNowPlaying() }
    }
    func controlProjection(_ command:PlayerRemoteCommand,revision:UUID) {
        guard projectionControlID == revision else { return }
        switch command {
        case .toggle: toggle()
        case .seek,.skip: _ = applyRemoteSeek(command)
        default: break
        }
    }
    let dlna = PlayerDLNAController()
    private var eligibleForDLNA:Bool {
        guard !usesEditedSource else { return false }
        guard let source,let library,library.activeVideo === self,seat.ownsDetail,source.kind == .video,
              (source.aid > 0 || source.episode > 0),source.cid > 0,historyScope == library.historyScope,
              owner == library.account?.id,!library.privacy.locked,!offline,!audioOnly,!live,
              ready,!busy,error == nil,!checkingMP4,!usingProjection,!inPictureInPicture,
              !requestingPicture,!player.isExternalPlaybackActive,!storySwitching,story == nil,
              source.interactive != true,!changingLanguage,language.isEmpty else { return false }
        return true
    }
    var canStartDLNA:Bool { eligibleForDLNA && !dlna.busy && !dlna.active }
    private typealias CastLink = PlayerCastContinuationPolicy
    private enum TelevisionStream {
        case direct(URL,Int)
        case relay(PlayerCastRelayPolicy.Source)
        func deliveredQuality(selected:Int) -> Int? {
            let value:Int
            switch self {
            case .direct(_,let q):value = q
            case .relay(.dash(let pair)):value = pair.video.id
            case .relay(.single):value = selected
            }
            return value > 0 ? value : nil
        }
        var destination:CastLink.Destination {
            switch self {
            case .direct(let url,_):return .init(url:url)
            case .relay(let source):return .init(source:source)
            }
        }
    }
    private var castState:CastLink.State? {
        didSet { if castState == nil { televisionQuality = nil } }
    }
    private(set) var televisionQuality:Int?
    var televisionQualitySelection:PlayerCastContinuationPolicy.Selection? {
        guard castMatchesPage,canStartTrackChange,!dlna.failedAtReceiver,!requestedPlay,!playing,
              player.rate == 0,sound.rate == 0,!compatible,storyPrompt == nil,
              let position = dlna.confirmedPosition,position.isFinite,position >= 0,
              duration.isFinite,position < duration,
              qualityMenu.contains(where:{ $0.id > 0 && $0.id != quality && $0.available }) else { return nil }
        return televisionSelection(.reload)
    }
    func selectTelevisionQuality(_ item:Streams.QualityOption,selection:PlayerCastContinuationPolicy.Selection) {
        guard item.available,item.id > 0,item.id != quality,streams?.response == item.response,
              selection == televisionQualitySelection,qualityMenu.contains(item),
              let id = selection.previous?.session,id == dlna.sessionID,
              UIApplication.shared.applicationState == .active else { return }
        changeQuality(item.id,receiver:id)
    }
    private var castMatchesPage:Bool {
        guard let castState,castState.context == castContext,let source,ready,!busy,!offline,!live,!audioOnly,
              castState.signature.aid == source.aid,castState.signature.cid == source.cid,
              castState.signature.episode == source.episode,castState.signature.quality == quality else { return false }
        return true
    }
    var surfaceClock:Double { dlna.active ? dlna.position : clock }
    var surfaceDuration:Double { dlna.active ? dlna.duration : duration }
    var surfaceBuffered:Double { dlna.active ? dlna.bufferedPosition : bufferedTo }
    var surfacePlaying:Bool { dlna.active ? dlna.isPlaying : playing }
    var surfaceBuffering:Bool { dlna.active ? dlna.isBuffering : buffering }
    var surfaceWillPause:Bool { dlna.active ? dlna.isPlaying || dlna.isBuffering : toggleWillPause }
    var surfaceSeekable:Bool {
        if dlna.active { return castMatchesPage && !dlna.busy && dlna.canSeek && dlna.duration > 0 }
        return ready && !live && !dlna.busy && duration.isFinite && duration > 0
    }
    func surfaceToggle(session:UUID?) {
        guard session == dlna.sessionID,!dlna.busy else { return }
        guard let session else { toggle(); return }
        guard !dlna.contact.suspended else { notice = "电视连接或视频身份尚未确认，请打开投屏面板"; return }
        guard castMatchesPage else { notice = "请到投屏面板查看电视正在播放的内容"; return }
        let shouldPause = surfaceWillPause
        Task { @MainActor [weak self] in
            guard let self,session == self.dlna.sessionID,self.castMatchesPage,!self.dlna.busy,
                  UIApplication.shared.applicationState == .active else { return }
            if shouldPause { await self.dlna.pause(session) }
            else if await self.dlna.play(session),self.dlna.sessionID == session,self.castMatchesPage { self.pause() }
            if self.dlna.sessionID == session,let message = self.dlna.issue { self.notice = message }
            self.refreshTelevisionRemote()
        }
    }
    func videoNoteSession(for item:Media) -> VideoNotePlayback.Session? {
        guard let library,library.ready,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let source,!audioOnly,!live,!offline,
              source.aid > 0,source.aid == item.aid,source.bv == item.bv,
              source.cid > 0,source.cid == item.cid else { return nil }
        return .init(scope:historyScope,playback:iteration,detail:seat.detail,receiver:dlna.sessionID,
                     aid:source.aid,bv:source.bv,cid:source.cid)
    }
    func noteSource(_ stamp:VideoNoteStamp,item:Media,session:VideoNotePlayback.Session) -> VideoNotePlayback.Route? {
        guard videoNoteSession(for:item) == session,stamp.cid != session.cid,let library else { return nil }
        var target = item
        target.cid = stamp.cid
        guard let copy = library.stored.first(where:{ $0.id == target.key }) else { return .stream }
        guard copy.item.bv == session.bv,copy.item.cid == stamp.cid,copy.playableFiles,
              VideoPartSwitchPolicy.fits(stamp.seconds,duration:Double(copy.item.duration)) else { return .onlineFallback }
        return .cache
    }
    func followVideoNote(_ stamp:VideoNoteStamp,item:Media,session:VideoNotePlayback.Session,
                         destination:VideoNotePlayback.Destination,route:VideoNotePlayback.Route? = nil) -> Bool {
        guard UIApplication.shared.applicationState == .active,videoNoteSession(for:item) == session,
              let library,let source,ready,!busy,error == nil,!controlsLocked,!storySwitching,storyPrompt == nil,
              !interruption.active,displacedIntent == nil,partPhase == .idle,
              !inPictureInPicture,!requestingPicture,!dlna.busy,
              VideoNotePlayback.destination(stamp,current:source.cid,duration:surfaceDuration,parts:parts) == destination
        else { return false }
        switch destination {
        case .current(let seconds):
            guard surfaceSeekable else { return false }
            surfaceSeek(Double(seconds),session:session.receiver)
        case .part(let cid,_,let seconds):
            // Use the regular part preparation path, including the local
            // copy fallback. Never seek the outgoing CID or change a cast.
            guard partOrigin != nil,let detail = videoDetailSnapshot,detail.media.aid == session.aid,
                  detail.media.bv == session.bv,
                  VideoNotePlayback.destination(stamp,current:source.cid,duration:surfaceDuration,
                      parts:detail.parts) == destination else { return false }
            guard let route,route == noteSource(stamp,item:item,session:session) else { return false }
            if route == .cache {
                beginPlayback(source,library:library,jump:seconds,part:cid,continuing:true,cacheOnly:true,selectedEpisode:true)
            } else {
                // A refused preparation must never tear down the current page.
                guard preparePart(source,library:library,cid:cid,jump:seconds,forced:nil,online:route == .onlineFallback),
                      pendingPartCID == cid else { return false }
            }
        }
        return true
    }

    func surfaceSeek(_ seconds:Double,session:UUID?) {
        guard seconds.isFinite,session == dlna.sessionID,!dlna.busy else { return }
        guard let session else { seek(seconds); return }
        guard surfaceSeekable else { return }
        Task { @MainActor [weak self] in
            guard let self,self.dlna.sessionID == session,self.surfaceSeekable,
                  UIApplication.shared.applicationState == .active else { return }
            await self.dlna.seek(seconds,session:session)
            if self.dlna.sessionID == session,let message = self.dlna.issue { self.notice = message }
            self.refreshTelevisionRemote()
        }
    }
    @ObservationIgnored private var castUpdate:Task<Void,Never>?
    private var castAttempt:UUID?
    @ObservationIgnored private var castReturnIntent:UInt = 0
    @ObservationIgnored private var observedSource:CastObservation?
    @ObservationIgnored private var receiverHandoff:CastLink.Handoff?
    private var localCastOwner:CastLink.Handoff.Owner? {
        guard eligibleForDLNA,!interruption.active,displacedIntent == nil,
              let scope = historyScope,let detail = seat.detail,
              let source,let item = player.currentItem else { return nil }
        return .init(scope:scope,detail:detail,iteration:iteration,pair:failurePair,route:outputRevision,
                     player:ObjectIdentifier(player),item:ObjectIdentifier(item),
                     audio:sound.currentItem.map { ObjectIdentifier($0) },key:source.key,
                     aid:source.aid,cid:source.cid,episode:source.episode,quality:quality,seek:seekRevision)
    }
    private func reconcileReceiverHandoff() {
        guard let pending = receiverHandoff else { return }
        let decision = pending.decision(current:localCastOwner,accepted:dlna.acceptedRequest,
            active:dlna.active,busy:dlna.busy,playing:dlna.isPlaying,googleSession:dlna.device?.googleRoute != nil)
        guard decision != .wait else { return }
        // Consume before pause() changes the remote command binding. Later
        // polls must not repeatedly pause, flush or overwrite local intent.
        receiverHandoff = nil
        if decision == .pauseLocal { pause() }
    }
    private struct CastObservation:Equatable {
        let player:ObjectIdentifier
        let video:URL
        let audio:URL?
        let key:String
        let bv:String
        let aid,cid,episode,quality:Int
        var session:UUID
    }
    private var castContext:CastLink.Context? {
        guard let scope = historyScope,let detail = seat.detail,let id = dlna.sessionID,let device = dlna.device,
              scope == library?.historyScope,owner == library?.account?.id,library?.privacy.locked == false,
              library?.activeVideo === self else { return nil }
        return .init(scope:scope,detail:detail,session:id,device:device)
    }
    private func castTracks(_ item:AVPlayerItem,media:Media,session:UUID) -> CastObservation? {
        guard !usesEditedSource else { return nil }
        guard item === player.currentItem,let video = (item.asset as? AVURLAsset)?.playbackAddress else { return nil }
        return CastObservation(player:ObjectIdentifier(player),video:video,
                               audio:(sound.currentItem?.asset as? AVURLAsset)?.playbackAddress,
                               key:media.key,bv:media.bv,aid:media.aid,cid:media.cid,episode:media.episode,
                               quality:quality,session:session)
    }
    private func rememberCast(_ stream:TelevisionStream,signature:CastLink.Signature,tracks:CastObservation) {
        guard let context = castContext else { return }
        // Keep the source that the TV actually acknowledged. If the user
        // changed tracks in flight, the next observation can still follow it.
        var accepted = tracks
        accepted.session = context.session
        observedSource = accepted
        televisionQuality = stream.deliveredQuality(selected:signature.quality)
        castState = .init(context:context,signature:signature,destination:stream.destination)
    }
    private func clearCastUpdate(keep:Bool) {
        receiverHandoff = nil
        castUpdate?.cancel()
        castUpdate = nil
        castAttempt = nil
        observedSource = nil
        if !keep { castState = nil; dlna.disconnect() }
    }
    // Only the same active detail, account and TV can follow a changed part.
    // An acknowledged replacement gets a fresh session ID so late UI and
    // remote commands for the previous track cannot act on the new one.
    private func followTelevision(_ item:AVPlayerItem) {
        guard dlna.active else {
            if castState != nil && !dlna.busy {
                // The controller already released this session. Disconnecting
                // again would erase the terminal reason or confirmed Stop.
                clearCastUpdate(keep:true)
                castState = nil
                if let message = dlna.issue { notice = message }
            }
            return
        }
        guard !dlna.busy,let saved = castState else { return }
        guard let context = castContext,saved.context == context,!offline,!live,!audioOnly,
              !inPictureInPicture,!player.isExternalPlaybackActive else {
            clearCastUpdate(keep:false)
            return
        }
        guard dlna.contact.identified,eligibleForDLNA,UIApplication.shared.applicationState == .active,
              qualitySwitch.pending == nil,audioSwitch.pending == nil,pendingSeek == nil,
              item.status == .readyToPlay,sound.currentItem == nil || sound.currentItem?.status == .readyToPlay,
              let source,
              let tracks = castTracks(item,media:source,session:context.session),
              tracks != observedSource else { return }
        clearCastUpdate(keep:true)
        observedSource = tracks
        let signature = CastLink.Signature(media:source,quality:quality,video:tracks.video,audio:tracks.audio)
        guard saved.shouldReload(context:context,signature:signature,active:dlna.active) else { return }
        let attempt = UUID()
        castAttempt = attempt
        castUpdate = Task { @MainActor [weak self,weak item] in
            guard let self,let item else { return }
            defer {
                if self.castAttempt == attempt {
                    self.castAttempt = nil
                    self.castUpdate = nil
                    self.refreshTelevisionRemote()
                }
            }
            func current() -> Bool {
                guard !Task.isCancelled,self.castAttempt == attempt,self.castContext == context,
                      self.castState == saved,let latest = self.source,item === self.player.currentItem,
                      self.castTracks(item,media:latest,session:context.session) == tracks else { return false }
                guard self.localCastOwner != nil,!self.dlna.busy,self.dlna.contact.identified,
                      self.library?.showLogin == false,UIApplication.shared.applicationState == .active else {
                    self.observedSource = nil
                    return false
                }
                return true
            }
            do {
                guard current() else { return }
                let stream = try await self.resolveTelevision(source,item:item)
                guard current() else { return }
                let action = saved.plan(context:context,signature:signature,active:self.dlna.active,
                                        destination:stream.destination,position:self.dlna.position,playing:self.dlna.isPlaying)
                switch action {
                case .ignore:return
                case .update:self.rememberCast(stream,signature:signature,tracks:tracks)
                case .recast:
                    let relay:PlayerCastRelay?,url:URL
                    switch stream {
                    case .direct(let address,_):relay = nil; url = address
                    case .relay(let binding):
                        let next = try await PlayerCastRelay.open(source:binding,for:context.device)
                        guard current() else { next.stop(); return }
                        relay = next
                        url = next.mediaURL
                    }
                    let latest = saved.plan(context:self.castContext,signature:signature,active:self.dlna.active,
                                            destination:stream.destination,position:self.dlna.position,playing:self.dlna.isPlaying)
                    guard case .recast(let time,let autoplay) = latest else { relay?.stop(); return }
                    guard let owner = self.localCastOwner else { relay?.stop(); self.observedSource = nil; return }
                    let success = await self.dlna.cast(to:context.device,url:url,title:source.title,creator:source.name,
                        start:time,autoplay:autoplay,relay:relay,requestID:attempt,replacing:context.session,
                        permitted:{ [weak self] in
                            guard let self else { return false }
                            return self.castAttempt == attempt && self.localCastOwner == owner &&
                                self.library?.showLogin == false && UIApplication.shared.applicationState == .active
                        })
                    guard self.castAttempt == attempt,!Task.isCancelled,self.castState == saved else { return }
                    if self.dlna.active,self.dlna.acceptedRequest == attempt,self.dlna.sessionID != context.session,
                       self.dlna.device == context.device,self.castContext?.scope == context.scope,
                       self.castContext?.detail == context.detail {
                        self.rememberCast(stream,signature:signature,tracks:tracks)
                    }
                    if !success { self.notice = self.dlna.issue ?? "电视未确认切换，请查看电视上的播放状态" }
                }
            } catch {
                if current() { self.notice = "未能取得新的投屏线路。电视可能仍在播放之前的视频。" }
            }
        }
    }
    private func resolveTelevision(_ source:Media,item:AVPlayerItem) async throws -> TelevisionStream {
        typealias Routes = PlayerCastRoutePolicy
        let problem:Error
        do {
            let data = try await Service.shared.televisionResponse(for:source,quality:quality,owner:owner)
            try Task.checkCancellation()
            if let route = try? Projection(data),let url = route.urls.first(where:PlayerDLNAProtocol.validMedia) {
                return .direct(url,route.quality)
            }
            if let pair = try Routes.dash(response:data,quality:quality),pair.durationMS > 0 {
                return .relay(.dash(pair))
            }
            guard Routes.permitsEmptyRoute(data) else {
                throw Failure("未取得可供电视播放的完整线路。请使用 AirPlay 或屏幕镜像。")
            }
            problem = Routes.NoSingleFile()
        } catch {
            try Task.checkCancellation()
            guard Routes.allowsFallback(after:error) else { throw error }
            problem = error
        }

        // Never send the current playback URL to the receiver. Only relay
        // this same, already playing, authorized, combined audio/video asset.
        guard eligibleForDLNA,!dlna.busy,item === player.currentItem,source.key == self.source?.key,hasPlayed,
              !separateSound,sound.currentItem == nil,currentAudio == nil,
              let asset = item.asset as? AVURLAsset,PlayerDLNAProtocol.validMedia(asset.playbackAddress),
              !(try await asset.load(.hasProtectedContent)) else {
            throw Failure("电视线路暂时不可用，当前视频无法使用单文件中转")
        }
        let video = try await asset.loadTracks(withMediaType:.video)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        try Task.checkCancellation()
        guard item === player.currentItem,source.key == self.source?.key,
              let url = Routes.direct(after:problem,media:source,streams:streams,current:asset.playbackAddress,
                    separateAudio:separateSound || sound.currentItem != nil || currentAudio != nil,
                    authorized:eligibleForDLNA && !dlna.busy,played:hasPlayed,muxed:!audio.isEmpty && !video.isEmpty) else {
            throw Failure("没有获准中转的完整音视频，已保留本机播放")
        }
        return .relay(.single(url))
    }
    // Freeze the previous receiver and local presentation before asking for
    // consent. Device searches alone must not start or stop any playback.
    func televisionSelection(_ purpose:PlayerCastContinuationPolicy.Selection.Purpose)
        -> PlayerCastContinuationPolicy.Selection? {
        guard !dlna.busy,castAttempt == nil,televisionCommand == nil,let origin = localCastOwner,
              library?.showLogin == false,!controlsLocked,!dlna.isBuffering else { return nil }
        switch purpose {
        case .connect:
            guard canStartDLNA else { return nil }
        case .move:
            guard castMatchesPage,dlna.device?.googleRoute == nil,!dlna.failedAtReceiver,
                  dlna.confirmedPosition != nil else { return nil }
        case .reload:
            guard dlna.contact.identified,let state = castState,state.context == castContext else { return nil }
        }
        return .init(owner:origin,previous:castContext,command:dlna.commandID,purpose:purpose)
    }
    var canReturnFromTelevision:Bool {
        guard castMatchesPage,!dlna.busy,!dlna.isBuffering,!dlna.failedAtReceiver,
              !requestedPlay,!playing,player.rate == 0,sound.rate == 0,castAttempt == nil,
              localCastOwner != nil,let position = dlna.confirmedPosition,position.isFinite,position >= 0,
              duration.isFinite,position < duration else { return false }
        return true
    }
    // Only an acknowledged Stop can hand the playhead back. A disconnect,
    // a timeout and a player that is already running leave local time alone.
    @discardableResult func stopTelevision(_ id:UUID,resume:Bool = false) async -> Bool {
        guard id == dlna.sessionID,!dlna.busy,let context = castContext,
              !resume || (canReturnFromTelevision && UIApplication.shared.applicationState == .active) else { return false }
        let handoff = castMatchesPage ? localCastOwner.map {
            CastLink.Return(session:context.session,owner:$0,intent:castReturnIntent)
        } : nil
        guard await dlna.stop(id,resume:resume),!Task.isCancelled,dlna.sessionID == nil,dlna.lastStop?.session == id else {
            return false
        }
        if castState?.context == context { clearCastUpdate(keep:true); castState = nil }
        defer { refreshTelevisionRemote() }
        guard let seconds = handoff?.destination(dlna.lastStop,current:localCastOwner,intent:castReturnIntent,
                  localActive:playing || requestedPlay || player.rate != 0 || sound.rate != 0,
                  receiverActive:dlna.busy || dlna.active,duration:duration) else { return true }
        seek(seconds)
        if resume,UIApplication.shared.applicationState == .active,!controlsLocked,
           library?.showLogin == false,!interruption.active { play() }
        return true
    }
    func sendDLNA(_ device:PlayerDLNADevice,selection:PlayerCastContinuationPolicy.Selection) async throws {
        try Task.checkCancellation()
        guard selection == televisionSelection(selection.purpose),selection.accepts(device),
              UIApplication.shared.applicationState == .active,let source,source.key == selection.owner.key,
              let item = player.currentItem,let origin = localCastOwner else { throw CancellationError() }
        let token = iteration,scope = historyScope,revision = seekRevision,request = UUID()
        guard let detail = seat.detail,let tracks = castTracks(item,media:source,session:request) else {
            throw CancellationError()
        }
        let signature = CastLink.Signature(media:source,quality:tracks.quality,video:tracks.video,audio:tracks.audio)
        func ownsSource() -> Bool {
            guard !Task.isCancelled,token == iteration,scope == historyScope,detail == seat.detail,
                  revision == seekRevision,UIApplication.shared.applicationState == .active,
                  let latest = self.source,item === player.currentItem else { return false }
            return castTracks(item,media:latest,session:request) == tracks
        }
        func current() -> Bool {
            ownsSource() && televisionSelection(selection.purpose) == selection && selection.accepts(device)
        }
        let stream = try await resolveTelevision(source,item:item)
        guard current() else { throw CancellationError() }
        let url:URL,relay:PlayerCastRelay?
        switch stream {
        case .direct(let address,_):
            url = address
            relay = nil
        case .relay(let binding):
            let session = try await PlayerCastRelay.open(source:binding,for:device)
            guard current() else { session.stop(); throw CancellationError() }
            relay = session
            url = session.mediaURL
        }
        let start = selection.start(local:clock,total:duration,remote:dlna.confirmedPosition,sameVideo:castMatchesPage)
        let autoplay = selection.purpose == .connect || dlna.isPlaying ||
            (selection.purpose == .reload && (dlna.failedAtReceiver || requestedPlay || playing))
        // Once sent, the TV can acknowledge Play before its initial seek
        // finishes. Do not let a failed switch consume an old handoff.
        if selection.previous == nil { receiverHandoff = .init(request:request,owner:origin) }
        _ = await dlna.cast(to:device,url:url,title:source.title,creator:source.name,
                            start:start,autoplay:autoplay,relay:relay,requestID:request,
                            replacing:selection.previous?.session,moving:selection.purpose == .move,
                            permitted:{ [weak self] in
                                guard let self else { return false }
                                return self.localCastOwner == origin && self.library?.showLogin == false &&
                                    UIApplication.shared.applicationState == .active
                            })
        if receiverHandoff?.request == request { reconcileReceiverHandoff() }
        guard dlna.active,dlna.acceptedRequest == request,dlna.device == device,token == iteration,
              scope == historyScope,detail == seat.detail else { return }
        rememberCast(stream,signature:signature,tracks:tracks)
        if selection.purpose == .reload,autoplay,localCastOwner == origin,
           requestedPlay || playing || player.rate > 0 || sound.rate > 0 {
            receiverHandoff = .init(request:request,owner:origin)
            reconcileReceiverHandoff()
        }
        refreshTelevisionRemote()
    }
    var usingProjection:Bool { projectionQuality != nil }
    var separateSound:Bool {
        if usesEditedSource { return hasSeparateAudio }
        return ready && !audioOnly && !usingProjection && (offline ? localCopy?.separateAudio == true : currentAudio != nil)
    }
    var canPrepareProjection:Bool {
        !usesEditedSource && ready && !checkingMP4 && separateSound && !dlna.busy && !dlna.active && !live && !storySwitching && story == nil &&
            source?.interactive != true && !changingLanguage && language.isEmpty && owner == library?.account?.id
    }
    func prepareProjection() async throws {
        guard canPrepareProjection,let source,let originalItem = player.currentItem else { throw Failure("该视频暂不支持切换投屏线路") }
        let token = iteration
        var temporary:CachedExport?
        defer { temporary?.discard() }
        let urls:[URL],selectedQuality:Int
        if offline {
            guard let copy = localCopy,library?.privacy.locked != true else { throw Failure("请解锁后重试") }
            let output = try await CachedExport.prepare([copy],mode:.video,includeCaptions:false) { _,_ in }
            temporary = output
            guard output.errors.isEmpty,let mp4 = output.files.first,mp4.pathExtension == "mp4" else {
                throw Failure("该缓存的轨道不能无损合并，请使用屏幕镜像")
            }
            selectedQuality = copy.resources?.videoQuality ?? 0
            urls = [mp4]
        } else {
            let route = try await Service.shared.projection(for:source,quality:quality,owner:owner)
            urls = route.urls
            selectedQuality = route.quality
        }
        for url in urls {
            try Task.checkCancellation()
            guard iteration == token,canPrepareProjection,player.currentItem === originalItem else { throw CancellationError() }
            let candidate = asset(url)
            do {
                guard try await candidate.asset.load(.isPlayable) else { continue }
                let video = try await candidate.asset.loadTracks(withMediaType:.video)
                let audio = try await candidate.asset.loadTracks(withMediaType:.audio)
                guard !video.isEmpty,!audio.isEmpty else { continue }
            } catch { try Task.checkCancellation(); continue }
            try Task.checkCancellation()
            guard iteration == token,canPrepareProjection,player.currentItem === originalItem else { throw CancellationError() }
            let resume = requestedPlay && player.timeControlStatus != .paused
            if offline && library?.privacy.locked == true { throw CancellationError() }
            projectionExport = temporary
            temporary = nil
            projectionQuality = selectedQuality
            install(video:url,audio:nil,jump:clock,autoplay:resume,prepared:candidate)
            return
        }
        throw Failure("未能确认投屏文件同时含有视频和音频，已保留原线路")
    }
    func restoreLocalTracks(failed:Bool = false) {
        guard usingProjection,let video = localCopy?.video ?? videoHosts.first else { return }
        let audio = localCopy?.audio ?? audioHosts.first
        let at = failed ? requestedTime : clock
        let resume = requestedPlay && (failed || player.timeControlStatus != .paused)
        projectionQuality = nil
        if owner != library?.account?.id { stop(); return }
        discardFailedPlayers()
        projectionExport?.discard(); projectionExport = nil
        install(video:video,audio:audio,jump:at,autoplay:resume)
        if failed { notice = "投屏播放失败，已恢复本机音视频线路" }
    }
    @ObservationIgnored private var backupVariants:[Streams.Track] = []
    @ObservationIgnored private var languageWork:Task<Void,Never>?
    @ObservationIgnored private var languageTicket:UUID?
    private func cancelLanguageRequest() {
        languageTicket = nil
        voiceStage = nil
        languageWork?.cancel()
        languageWork = nil
        requestedLanguage = nil
    }
    private var codecs = VideoCodecSession()
    @ObservationIgnored private var previousCodecs:VideoCodecSession?
    @ObservationIgnored private var pendingCodec:VideoCodec?
    private(set) var codecHint:String?
    private(set) var currentVideo:Streams.Track?
    var currentCodec:VideoCodec? { currentVideo.flatMap { VideoCodec.family($0.codec) } }
    var codecOptions:[VideoCodec] {
        guard !usesEditedSource else { return [] }
        guard ready,!busy,!audioOnly,!live,!offline,!compatible,!checkingMP4,!usingProjection,
              !inPictureInPicture,!storySwitching,storyPrompt == nil,!changingLanguage,!controlsLocked,
              let streams,owner == library?.account?.id else { return [] }
        return codecs.options(streams,quality:quality)
    }
    // logPair can be nil until the user picks the only supported sound.
    // failurePair also identifies that pre-install state.
    var trackMenu:AdaptiveVideoPolicy.TrackMenu? {
        guard !usesEditedSource else { return nil }
        guard let source,let streams,!live,!offline,!usingProjection,!compatible else { return nil }
        return .init(visit:iteration,response:streams.response,pair:failurePair,output:outputRevision,
            media:source.key,listening:audioOnly,request:audioRequest,speed:rate,awaitingSound:awaitingSound,
            route:routeAudio.route)
    }
    private func acceptsTrackMenu(_ menu:AdaptiveVideoPolicy.TrackMenu) -> Bool {
        guard let library,!library.privacy.locked,!library.showLogin,library.account?.id == owner,
              historyScope == library.historyScope,
              (audioOnly ? library.listener === self : library.activeVideo === self),
              !interruption.active,displacedIntent == nil,!requestingPicture,!inPictureInPicture,
              !player.isExternalPlaybackActive,!dlna.busy,!dlna.active,!controlsLocked,
              !storySwitching,storyPrompt == nil,!checkingMP4,reportedDenial == nil,
              !changingLanguage,menu.matches(trackMenu,device:Self.policyForOutput(AVAudioSession.sharedInstance()))
        else { return false }
        return allowPartTrackChange()
    }
    func changeCodec(_ codec:VideoCodec,menu:AdaptiveVideoPolicy.TrackMenu) {
        guard acceptsTrackMenu(menu),let streams,codecOptions.contains(codec),codec != currentCodec,
              !busy else { return }
        guard canStartTrackChange else {
            showFeedback(.message("请等当前音画切换完成后再试","clock"))
            return
        }
        var next = codecs
        next.choose(codec)
        let track = next.select(streams,quality)
        guard track.id == quality,VideoCodec.family(track.codec) == codec else { return }
        samplePosition()
        let resume = trackChangePlayIntent
        let position = clock
        selectionChanged()
        cancelTierRequest()
        cancelUpgrade()
        if previousCodecs == nil { previousCodecs = codecs }
        automaticVideo?.interrupt()
        pendingCodec = codec
        codecs = next
        codecHint = nil
        recovery = SourceRecovery()
        qualitySwitch.begin(from:currentVideo ?? track,to:track,position:position,autoplay:resume)
        pendingManualQuality = qualitySwitch.pending?.id
        install(track:track,streams:streams,jump:position,autoplay:resume)
    }
    private(set) var currentAudio:Streams.Sound?
    private(set) var audioRequest = Pai.autoAudio
    private(set) var audioHint:String?
    private(set) var awaitingSound = false
    private(set) var requestedLanguage:String?
    private(set) var voiceStage:String?
    // A committed voice may have no eligible rollback (e.g. a change in
    // playback rights). Still wait for actual output before replacing it.
    private(set) var confirmingLanguage = false
    var changingLanguage:Bool { requestedLanguage != nil }
    private(set) var languages:[Translation] = []
    var language:String { streams?.language ?? "" }
    var audioOptions:[Streams.Sound] { usesEditedSource ? [] : streams?.sounds ?? [] }
    var ordinaryAudio:Bool { !usesEditedSource && streams?.ordinary != nil }
    var missingVideoSound:Bool {
        !usesEditedSource && !audioOnly && ready && !live && !offline && !compatible && !usingProjection &&
            streams?.isDash == true && currentAudio == nil && sound.currentItem == nil
    }
    func audioActionLabel(_ option:Streams.Sound) -> String {
        let same = audioOptions.filter { $0.label == option.label }.count > 1
        let label = option.label + (same ? " · \(option.id)" : "")
        if !ordinaryAudio,option.kind != .standard,rate > Pai.premiumAudioSpeed {
            return label + " · 切至 1× 播放"
        }
        return label
    }
    func selectSound(_ id:Int,menu:AdaptiveVideoPolicy.TrackMenu) {
        guard acceptsTrackMenu(menu),ready || awaitingSound,
              id == Pai.autoAudio ? ordinaryAudio : audioOptions.contains(where:{ $0.id == id }) else { return }
        // A later sound tap may replace an earlier sound request. Never
        // dismantle a video decoder or a pending two-player seek for it.
        guard awaitingSound || (pendingSeek == nil && qualitySwitch.pending == nil &&
              choosingCDN == nil && !confirmingLanguage) else {
            showFeedback(.message("请等当前定位或音画切换完成后再试","clock"))
            return
        }
        cancelTierRequest()
        cancelUpgrade()
        changeAudio(id,automatic:false)
    }
    var codecName:String? { currentVideo.flatMap { VideoCodec.family($0.codec)?.title } ?? localCopy?.resources?.codecLabel }
    var audioName:String? { currentAudio?.label ?? localCopy?.resources?.audioLabel }
    private var cdnHealth = PlaybackCDNHealth()
    @ObservationIgnored private var chosenMirrors:(video:URL,audio:URL?)?
    private var choosingCDN:PlaybackCDN.Selection?
    @ObservationIgnored private var cdnReceipt:PlaybackCDN.Receipt?
    var pendingCDN:PlaybackCDN.Option? { choosingCDN?.option }
    private var playbackCDN:PlaybackCDN? {
        guard !usesEditedSource else { return nil }
        guard ready,!busy,!audioOnly,!offline,!live,!compatible,!checkingMP4,!usingProjection,
              !inPictureInPicture,!requestingPicture,!player.isExternalPlaybackActive,!portraitPager,
              !storySwitching,storyPrompt == nil,!changingLanguage,!controlsLocked,!awaitingSound,
              error == nil,!interruption.active,displacedIntent == nil,!dlna.active,!dlna.busy,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let source,let streams,let currentVideo else { return nil }
        return PlaybackCDN(item:source,scope:historyScope,iteration:iteration,pair:failurePair,streams:streams,
                           track:currentVideo,voice:currentAudio,video:videoHosts,audio:audioHosts,
                           missing:missingMedia,health:cdnHealth,uptime:ProcessInfo.processInfo.systemUptime,
                           now:Date.now.timeIntervalSince1970)
    }
    var cdnOptions:[PlaybackCDN.Option] { playbackCDN?.options ?? [] }
    var canSetPlaybackCDN:Bool {
        guard let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id,logPair != nil,
              let source,source.kind == .video,source.interactive != true,source.episode == 0,
              !live,!audioOnly,!offline,!controlsLocked,!busy,ready,!inPictureInPicture,!requestingPicture,
              !player.isExternalPlaybackActive,!storySwitching,!changingLanguage else { return false }
        return true
    }
    func setPlaybackCDN(_ choice:PlaybackCDNPreference,for pair:UUID?) {
        guard let pair,pair == logPair,canSetPlaybackCDN,UIApplication.shared.applicationState == .active,
              PlaybackCDNPreference.saved() != choice else { return }
        UserDefaults.standard.set(choice.id,forKey:PlaybackCDNPreference.key)
        cancelPreheat()
        showFeedback(.message("下次载入线路 · " + choice.title,"network"))
    }
    @ObservationIgnored private let cdnMeasurements = PlaybackCDNMeasurements()
    var canMeasureCDN:Bool {
        !dlna.active && !dlna.busy && choosingCDN == nil && canReplaceCDN && playbackCDN != nil
    }
    func cdnMeasurementsForDisplay(path:NWPath,now:TimeInterval) -> [PlaybackCDNSample.Row] {
        guard let plan = playbackCDN,!dlna.active,!dlna.busy else { return [] }
        return cdnMeasurements.rows(plan,path:path,now:now)
    }
    private func measuredRoutes(for item:Media,scope:HistoryScope,path:NWPath?,
                                track:Streams.Track,sound:Streams.Sound?,eligible:[URL],audio:[URL],
                                wall:TimeInterval) -> (video:[URL],audio:[URL])? {
        let now = ProcessInfo.processInfo.systemUptime
        guard !audioOnly,!live,!offline,item.kind == .video,item.episode == 0,item.interactive != true,
              let library,library.activeVideo === self,historyScope == scope,scope == library.historyScope,
              !library.privacy.locked,!library.showLogin,owner == library.account?.id,
              let path,let pick = cdnMeasurements.recommendation(on:path,scope:scope.session,now:now) else { return nil }
        return pick.prefer(pictures:track.urls,sounds:sound?.track.urls ?? [],eligibleVideo:eligible,
            eligibleAudio:audio,wall:wall,cooling:{ self.cdnHealth.cooling($0,item:item.key,session:scope.session,now:now) })
    }
    func measureCDN(_ identity:PlaybackCDN.Identity,path:NWPath,
                    update:@escaping @MainActor @Sendable (PlaybackCDNSample.Progress) -> Void) async {
        await cdnMeasurements.measure(identity,path:path,update:update) { [weak self] in
            guard let self,self.canMeasureCDN else { return nil }
            return self.playbackCDN
        }
    }

    // A menu belongs to the actual AVKit presentation. The track pair is
    // meaningful offline too, even though there is no network log pair.
    var nativeToolOwner:Library? {
        guard let library,library.activeVideo === self,library.ready,!library.privacy.locked,
              !library.showLogin,let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,seat.detail != nil,fullscreenTools != nil,customScreen == nil,
              inFullScreen,ready,!busy,!live,!audioOnly,!controlsLocked,!requestingPicture,!inPictureInPicture,
              !usingProjection,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              !storySwitching,storyPrompt == nil,!interruption.active,displacedIntent == nil,
              error == nil,player.currentItem != nil else { return nil }
        return library
    }
    var nativeToolVisit:FullscreenMenu.Visit? {
        guard let library = nativeToolOwner,let source else { return nil }
        return .init(source,scope:library.historyScope,seat:seat.detail,pair:failurePair)
    }
    // PlaybackNetworkDiagnostics. An AVPlayer access log is optional (for
    // example progressive files may have none). Never substitute probe speeds.
    var logPair:UUID? {
        guard !offline,!usingProjection,!dlna.active,source != nil,player.currentItem != nil,
              let library,!library.privacy.locked,owner == library.account?.id,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id)
        else { return nil }
        return failurePair
    }
    let playbackIssues = PlaybackIssues()
    private var recoveryOwner:PlaybackRecoveryTrace.Owner? {
        guard ordinaryLoad,let source,source.cid > 0,let scope = historyScope,
              source.interactive != true,!usingProjection,!dlna.active,let library,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),ownsMute(library),
              !library.showLogin,!library.privacy.locked else { return nil }
        return .init(visit:iteration,session:scope.session,bv:source.bv,cid:source.cid)
    }
    private var logRecovery:Bool {
        let defaults = UserDefaults.standard
        return !defaults.bool(forKey:"privateMode") &&
            (defaults.object(forKey:PlaybackIssuePolicy.key) as? Bool ?? PlaybackIssuePolicy.defaultEnabled)
    }
    private func recordRecovery(_ step:PlaybackRecoveryTrace.Step) {
        guard logRecovery else { playbackIssues.clear(); return }
        guard let owner = recoveryOwner else { return }
        playbackIssues.record(step,for:owner)
    }
    var recoveryEvents:[String] {
        logRecovery ? playbackIssues.recovery.lines(for:recoveryOwner) : []
    }
    func failureReport(for pair:UUID) -> String? {
        guard pair == logPair,error != nil,recoveryOwner != nil,
              !UserDefaults.standard.bool(forKey:"privateMode"),
              UIApplication.shared.applicationState == .active else { return nil }
        return information.failureSummary(steps:recoveryEvents)
    }
    var failureReportPair:UUID? {
        error != nil && recoveryOwner != nil ? logPair : nil
    }
    private(set) var qualityFailure:QualitySwitchFailure?
    private func reportQualityRollback(_ change:TrackSwitchGate<Streams.Track>.Pending,
                                       reason:QualitySwitchFailure.Reason) {
        let defaults = UserDefaults.standard
        guard !live,!audioOnly,!offline,!defaults.bool(forKey:"privateMode"),
              error == nil,!awaitingSound,let pair = logPair else { return }
        let failure = QualitySwitchFailure(id:change.id,pair:pair,requested:change.target.id,
            previous:change.previous.id,targetCodec:VideoCodec.family(change.target.codec),
            previousCodec:VideoCodec.family(change.previous.codec),reason:reason)
        publishQualityFailure(failure)
    }
    private func checkInitialQuality() {
        guard let check = initialQualityCheck else { return }
        let awaiting = loadingQualityTiers == check.response
        guard !awaiting else { return }
        initialQualityCheck = nil
        guard check.pair == logPair,let streams,streams.response == check.response,
              let library,let currentVideo,quality == currentVideo.id,qualityFailure == nil,
              qualitySwitch.pending == nil,!compatible,!checkingMP4,!live,!audioOnly,!offline,
              !player.isExternalPlaybackActive,!storySwitching,error == nil else { return }
        guard let failure = QualitySwitchFailure.initial(pair:check.pair,target:check.target,actual:currentVideo,
            streams:streams,codecs:codecs,loggedIn:library.account != nil,vip:library.account?.activeVIP,
            awaitingTiers:awaiting,dataSaverLimited:check.limited) else { return }
        publishQualityFailure(failure)
    }
    private func publishQualityFailure(_ failure:QualitySwitchFailure) {
        let defaults = UserDefaults.standard
        guard logPair == failure.pair,!defaults.bool(forKey:"privateMode") else { return }
        if defaults.object(forKey:PlaybackIssuePolicy.key) as? Bool ?? PlaybackIssuePolicy.defaultEnabled {
            playbackIssues.recordFailure(failure)
        }
        if QualitySwitchFailure.allowed(defaults) { qualityFailure = failure }
    }
    func dismissQualityFailure(_ failure:QualitySwitchFailure,acknowledged:Bool) {
        guard qualityFailure?.id == failure.id else { return }
        if acknowledged,logPair == failure.pair,!UserDefaults.standard.bool(forKey:"privateMode") {
            failure.acknowledge(current:qualityFailure?.id)
        }
        qualityFailure = nil
    }
    private var issueSample:PlaybackIssuePolicy.Sample? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey:PlaybackIssuePolicy.key) as? Bool ?? PlaybackIssuePolicy.defaultEnabled,
              !defaults.bool(forKey:"privateMode"),!audioOnly,!live,logPair != nil,
              UIApplication.shared.applicationState == .active,displacedIntent == nil,!inPictureInPicture,
              !requestingPicture,!interruption.active,!player.isExternalPlaybackActive,
              error == nil,let item = player.currentItem,item.status != .failed,
              display?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return nil }
        let state = player.timeControlStatus
        return .init(ready:item.status == .readyToPlay,running:state == .playing,
                     waiting:state == .waitingToPlayAtSpecifiedRate,wants:player.rate > 0 || state == .waitingToPlayAtSpecifiedRate,
                     frame:firstFrame,position:Int(exactly:(item.currentTime().seconds*1000).rounded()) ?? -1)
    }
    private func sampleIssues() {
        let defaults = UserDefaults.standard
        guard (defaults.object(forKey:PlaybackIssuePolicy.key) as? Bool ?? PlaybackIssuePolicy.defaultEnabled),
              !defaults.bool(forKey:"privateMode"),library?.privacy.locked == false else {
            playbackIssues.clear()
            return
        }
        guard let issueSample else { playbackIssues.hide(); return }
        playbackIssues.sample(issueSample)
    }
    private static func diagnosticEvent(_ item:AVPlayerItem,host:String?) async -> PlaybackLogEvent? {
        await withCheckedContinuation { reply in
            item.fetchAccessLog { log in
                guard let event = log?.events.last else { reply.resume(returning:nil); return }
                var matched = 0
                if let host,let events = log?.events {
                    for entry in events where entry.numberOfMediaRequests > 0 && entry.numberOfBytesTransferred > 0 {
                        guard let uri = entry.uri,URL(string:uri)?.host?.lowercased() == host else { continue }
                        matched += min(Int.max-matched,entry.numberOfMediaRequests)
                    }
                }
                reply.resume(returning:PlaybackLogEvent(bytes:event.numberOfBytesTransferred,
                    bitrate:event.observedBitrate,requests:event.numberOfMediaRequests,
                    stalls:event.numberOfStalls,dropped:event.numberOfDroppedVideoFrames,matched:matched))
            }
        }
    }
    @ObservationIgnored private var parallelSampleAt:TimeInterval?
    private func endParallelRead() {
        guard parallelSampleAt != nil else { return }
        parallelSampleAt = nil
        PlaybackMediaTransfer.shared.retirePair(failurePair)
    }
    private func publishParallelRead(_ main:AVPlayerItem) {
        guard ready,!audioOnly,!live,!offline,!compatible,!usingProjection,!usesEditedSource,
              !dlna.active,!dlna.busy,!player.isExternalPlaybackActive,!requestingPicture,!inPictureInPicture,
              !interruption.active,!storySwitching,storyPrompt == nil,displacedIntent == nil,error == nil,
              !scrubbingTimeline,requestedPlay || player.timeControlStatus == .playing,
              UIApplication.shared.applicationState == .active,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let source,source.kind == .video,source.episode == 0,
              source.interactive != true,streams?.isDash == true,let currentVideo,
              let video = main.asset as? AVURLAsset,video.url.scheme == PlaybackMediaTransfer.scheme,
              !UserDefaults.standard.bool(forKey:"privateMode") else { endParallelRead(); return }
        let stamp = ProcessInfo.processInfo.systemUptime
        if let last = parallelSampleAt,stamp-last < 0.45 { return }
        let pinned = chosenMirrors != nil || PlaybackCDNPreference.saved().id != "auto"
        func eligible(_ installed:AVURLAsset,_ candidates:[URL],authorized:[URL],voice:Bool) -> [URL] {
            let primary = installed.playbackAddress
            guard candidates.first == primary,authorized.contains(primary) else { return [] }
            return missingMedia.remaining(candidates,audio:voice).filter { url in
                (!pinned || url == primary) && authorized.contains(url) &&
                    !cdnHealth.cooling(url,item:source.key,session:scope.session,now:stamp)
            }
        }
        let pictures = eligible(video,videoHosts,authorized:currentVideo.urls,voice:false)
        let soundAsset = sound.currentItem?.asset as? AVURLAsset
        let voices = soundAsset.map { eligible($0,audioHosts,authorized:currentAudio?.track.urls ?? [],voice:true) } ?? []
        guard !pictures.isEmpty || !voices.isEmpty else { endParallelRead(); return }
        parallelSampleAt = stamp
        let available = max(0,bufferedTo-clock)
        let stalled = hasPlayed && requestedPlay && pendingSeek == nil && audioSeek == nil &&
            player.timeControlStatus == .waitingToPlayAtSpecifiedRate && available < 1 && !busy
        PlaybackMediaTransfer.shared.playback(pair:failurePair,scope:scope.session,main:video,video:pictures,
            audio:soundAsset,sound:voices,buffer:available,stalled:stalled)
    }
    var transferPair:UUID? {
        guard !live,!inPictureInPicture,!player.isExternalPlaybackActive,
              !UserDefaults.standard.bool(forKey:"privateMode"),
              (player.currentItem?.asset as? AVURLAsset)?.url.scheme == PlaybackMediaTransfer.scheme
        else { return nil }
        return logPair
    }
    func transferSample(_ pair:UUID) async -> PlaybackNetworkSpeedPolicy.Telemetry? {
        guard pair == transferPair,let main = player.currentItem,
              let asset = main.asset as? AVURLAsset else { return nil }
        let audio = sound.currentItem
        let sample = await PlaybackMediaTransfer.shared.telemetry(main:asset,audio:audio?.asset as? AVURLAsset)
        guard !Task.isCancelled,pair == transferPair,main === player.currentItem,audio === sound.currentItem else { return nil }
        return sample
    }
    func networkLog(_ pair:UUID) async -> PlaybackInformation {
        guard !usesEditedSource,logPair == pair,let main = player.currentItem else { return .init() }
        let audio = sound.currentItem
        var output = PlaybackInformation()
        for (label,item) in [("主轨",main as AVPlayerItem?),("音轨",audio)] {
            guard let item else { continue }
            let target = main === item ? playbackCDN?.probeTargets.first(where:{ $0.option.current }) : nil
            let event = await Self.diagnosticEvent(item,host:target?.host)
            guard !Task.isCancelled,logPair == pair else { return .init() }
            let status = await Self.mediaStatus(item)
            guard !Task.isCancelled,logPair == pair,main === player.currentItem,audio === sound.currentItem else { return .init() }
            if let target,let event,playbackCDN?.probeTargets.contains(where:{ $0.option == target.option }) == true {
                cdnMeasurements.record(event.matched,host:target.host,item:main,scope:target.option.identity.session)
            }
            if let event { event.append(to:&output,label:label,video:main === item && !audioOnly) }
            if status.code != 0 { output.add(label+"最近错误码",String(status.code)) }
        }
        return output
    }

    private var canStartTrackChange:Bool { choosingCDN == nil && trackOutputAvailable }
    private var trackOutputAvailable:Bool { trackChangeContext && pendingSeek == nil && audioSeek == nil }
    private var trackChangeContext:Bool {
        partPhase.mayChangeTracks && !confirmingLanguage && !interruption.active && displacedIntent == nil &&
        !requestingPicture && !inPictureInPicture &&
        qualitySwitch.pending == nil && audioSwitch.pending == nil
    }
    private var trackChangePlayIntent:Bool {
        // Pausing failed output while a new CID loads is not a Pause command.
        if outgoingFailure != nil { return tapPlaybackIntent }
        return !interruption.active && displacedIntent == nil &&
            PlaybackCDN.resume(paused:player.timeControlStatus == .paused,requested:requestedPlay,
                               running:player.rate > 0,buffering:buffering)
    }
    private var canReplaceCDN:Bool { choosingCDN == nil && canSelectMirror }
    private var canSelectMirror:Bool {
        trackOutputAvailable && voiceReturn == nil && reportedDenial == nil && !bulletScrubbing &&
        dragPreview == nil && audioHandoff == nil && !sleepDeadlinePassed &&
        player.status != .failed && player.currentItem?.status == .readyToPlay &&
        (currentAudio == nil ? sound.currentItem == nil : sound.currentItem?.status == .readyToPlay) &&
        sound.status != .failed && UIApplication.shared.applicationState == .active
    }
    func chooseNextCDN(_ identity:PlaybackCDN.Identity) {
        guard let rows = playbackCDN?.options,rows.first?.identity == identity else { return }
        guard let next = PlaybackCDN.next(rows,after:pendingCDN) else {
            showFeedback(.message("没有其他可用线路","network.slash"))
            return
        }
        chooseCDN(next)
    }
    private func awaitCDNOutput(_ message:String,recovery:Bool = false) {
        guard ready,logPair == failurePair,!audioOnly,!usingProjection,!live,!offline else { return }
        cdnReceipt = .init(pair:failurePair,output:outputRevision,detail:seat.detail,seek:seekRevision,
                           message:message,recovery:recovery)
    }
    private func settleCDNOutput(_ main:AVPlayerItem) {
        guard let receipt = cdnReceipt else { return }
        guard receipt.belongs(pair:failurePair,output:outputRevision,detail:seat.detail,seek:seekRevision),
              logPair == failurePair,let library,library.activeVideo === self,!library.showLogin,
              !inPictureInPicture,!requestingPicture,!usingProjection,!dlna.active,!dlna.busy,
              !player.isExternalPlaybackActive,!interruption.active,displacedIntent == nil,
              UIApplication.shared.applicationState == .active else {
            cdnReceipt = nil
            return
        }
        guard localOutputReady(main) else { return }
        cdnReceipt = nil
        let paused = !requestedPlay && player.rate == 0
        if receipt.recovery { recordRecovery(paused ? .paused : .restored) }
        if !controlsLocked,feedback == nil,choosingCDN == nil,!storySwitching,partSelection == nil {
            let text = paused && receipt.recovery ? PlaybackRecoveryTrace.Step.paused.rawValue : receipt.message
            showFeedback(.message(text,"checkmark.circle"),seconds:receipt.recovery ? 4 : 1.8)
        }
    }
    func chooseCDN(_ option:PlaybackCDN.Option) {
        guard let plan = playbackCDN,plan.options.contains(option),allowPartTrackChange() else { return }
        if option.current {
            let cancelled = choosingCDN != nil
            choosingCDN = nil
            showFeedback(.message(cancelled ? "已保留当前线路" : "已是当前线路","checkmark.circle"))
            return
        }
        guard plan.change(option) != nil,canSelectMirror,let main = player.currentItem else {
            showFeedback(.message("请等当前定位或音画切换完成后再试","clock"))
            return
        }
        let other = sound.currentItem
        let ticket = PlaybackCDN.Selection(option:option,output:outputRevision,detail:seat.detail,seek:seekRevision)
        cancelTierRequest()
        cancelUpgrade()
        automaticVideo?.interrupt()
        selectionChanged()
        choosingCDN = ticket
        Task { @MainActor [weak self] in
            let videoStatus = await Self.mediaStatus(main)
            guard self?.choosingCDN?.id == ticket.id else { return }
            let audioStatus = await Self.mediaStatus(other)
            guard let self,let pending = self.choosingCDN,pending.id == ticket.id else { return }
            self.choosingCDN = nil
            guard self.player.currentItem === main,self.sound.currentItem === other,
                  self.logPair == option.identity.pair,self.ready,
                  !self.stopForRefusal(videoStatus:videoStatus.code,audioStatus:audioStatus.code),
                  let latest = self.playbackCDN,
                  ticket.current(pending,output:self.outputRevision,detail:self.seat.detail,
                                 seek:self.seekRevision,choices:latest.options),
                  self.canReplaceCDN,!self.expireSleepTimer(),
                  let change = latest.change(option),let video = change.video.first else { return }
            // Read the clock and AVKit intent *after* the two asynchronous
            // log checks. A native pause can precede the next transport tick.
            self.samplePosition()
            let at = self.clock
            let resume = PlaybackCDN.resume(paused:self.player.timeControlStatus == .paused,
                                             requested:self.requestedPlay,running:self.player.rate > 0,buffering:self.buffering)
            // An explicit route wins over a later automatic representation
            // change, which would rebuild both lists from the response.
            let keepSound = !change.soundOnly && self.canKeepMirrorAudio(change.audio)
            self.missingMedia.userSelected(video,audio:false)
            self.missingMedia.userSelected(change.audio.first,audio:true)
            self.chosenMirrors = (video,change.audio.first)
            if self.effectiveVideoMode.locked == nil { self.setVideoMode(.preset) }
            self.videoHosts = change.video
            self.audioHosts = change.audio
            self.warmSound = nil
            if change.soundOnly,let audio = change.audio.first {
                self.recoveryHint = "正在更换音频线路"
                self.replaceAudio(audio,main:main)
            } else {
                self.warmPicture = nil
                self.recoveryHint = "正在更换播放线路"
                self.install(video:video,audio:change.audio.first,jump:at,autoplay:resume,retainingSound:keepSound)
            }
            self.awaitCDNOutput("已切换至 " + option.title)
        }
    }
    // The temporary media belongs to this installed pair only. Keep the
    // server-supplied tracks and mirror lists intact for an explicit return.
    private var editedSource:PlaybackSourceEdit.Links?
    var usesEditedSource:Bool { editedSource != nil }
    var sourceEditorOwner:PlaybackSourceEdit.Owner? {
        guard canSetPlaybackCDN,seat.ownsDetail,let detail = seat.detail,
              let source,source.bv.hasPrefix("BV"),source.cid > 0,source.episodeRestriction == nil,
              let scope = historyScope,let pair = logPair,streams != nil,currentVideo != nil,
              !videoHosts.isEmpty,!compatible,!checkingMP4,!portraitPager,!preparingSelection,
              !dlna.busy,!dlna.active,!usingProjection,!awaitingSound,!storySwitching,storyPrompt == nil,
              !bulletScrubbing,dragPreview == nil,!sleepDeadlinePassed,audioHandoff == nil,
              canStartTrackChange,pendingCodec == nil,reportedDenial == nil,voiceReturn == nil,
              recoveryHint == nil,error == nil,player.status != .failed,player.currentItem?.status == .readyToPlay,
              sound.currentItem == nil || (sound.status != .failed && sound.currentItem?.status == .readyToPlay)
        else { return nil }
        return .init(bv:source.bv,cid:source.cid,account:scope.session,visit:iteration,pair:pair,
                     output:outputRevision,seat:detail)
    }
    func openSourceEditor(_ expected:PlaybackSourceEdit.Owner) -> PlaybackSourceEdit.Form? {
        guard expected.matches(sourceEditorOwner),let video = videoHosts.first,let source else { return nil }
        let original = PlaybackSourceEdit.Links(video:video,audio:audioHosts.first)
        return .init(owner:expected,title:source.title,original:original,current:editedSource ?? original)
    }
    private static func editedAsset(_ url:URL) -> AVURLAsset {
        var options:[String:Any] = [AVURLAssetHTTPCookiesKey:[HTTPCookie]()]
        let now = Date.now.timeIntervalSince1970
        if PlaybackCDN.allowed(url,now:now) || PlaybackCDN.allowed(url,now:now,trackRetry:true) {
            options[AVURLAssetHTTPUserAgentKey] = Service.ua
            options["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer":Service.site]
        }
        return AVURLAsset(url:url,options:options)
    }
    // Do not replace either player until AVFoundation can read both tracks.
    // Cancellation has no effect on the original items still on screen.
    func applySourceEdit(_ links:PlaybackSourceEdit.Links,form:PlaybackSourceEdit.Form) async -> String? {
        let changed = "播放状态已变化，请重新打开地址编辑器"
        guard form.owner.matches(sourceEditorOwner),UIApplication.shared.applicationState == .active,
              !Task.isCancelled else { return changed }
        if links == form.original {
            if usesEditedSource { restoreEditedSource(failed:false) }
            return nil
        }
        guard PlaybackSourceEdit.Links(picture:links.video.absoluteString,sound:links.audio?.absoluteString ?? "") == links
        else { return "播放地址无效" }
        let picture = Self.editedAsset(links.video)
        let audio = links.audio.map { Self.editedAsset($0) }
        let embedded:[AVAssetTrack]
        do {
            embedded = try await withTaskCancellationHandler {
                guard try await picture.load(.isPlayable),
                      !(try await picture.loadTracks(withMediaType:.video)).isEmpty
                else { throw URLError(.cannotDecodeContentData) }
                if let audio {
                    guard try await audio.load(.isPlayable),
                          !(try await audio.loadTracks(withMediaType:.audio)).isEmpty
                    else { throw URLError(.cannotDecodeContentData) }
                    return try await picture.loadTracks(withMediaType:.audio)
                }
                return []
            } onCancel: {
                picture.cancelLoading()
                audio?.cancelLoading()
            }
        } catch {
            return "无法读取视频或音频轨道，仍保留当前线路"
        }
        guard !Task.isCancelled,form.owner.matches(sourceEditorOwner),
              UIApplication.shared.applicationState == .active,!expireSleepTimer() else { return changed }
        samplePosition()
        let position = PlaybackSourceEdit.position(sample:clock,requested:requestedTime,loading:false)
        let resume = trackChangePlayIntent && !queuedAudioPause
        cancelPreheat()
        cancelTierRequest()
        cancelUpgrade()
        automaticVideo?.interrupt()
        selectionChanged()
        warmPicture = nil
        warmSound = nil
        let main = AVPlayerItem(asset:picture)
        // A user may provide a muxed video and a separate replacement sound.
        // Disable the embedded track to prevent simultaneous audio playback.
        if !embedded.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = embedded.map { original in
                let input = AVMutableAudioMixInputParameters(track:original)
                input.setVolume(0,at:.zero)
                return input
            }
            main.audioMix = mix
        }
        install(video:links.video,audio:links.audio,jump:position,autoplay:resume,prepared:main,
                preparedAudio:audio.map { AVPlayerItem(asset:$0) },temporary:links)
        awaitCDNOutput("已应用临时播放地址")
        return nil
    }
    private func restoreEditedSource(failed:Bool) {
        guard usesEditedSource else { return }
        guard let source,let library,let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),owner == library.account?.id,
              !library.privacy.locked,!library.showLogin,!offline,!live,!audioOnly,!usingProjection,
              !dlna.active,!dlna.busy else {
            editedSource = nil
            finishRecovery("当前播放会话已变化，请重新打开视频",code:0)
            return
        }
        let loading = !firstFrame || pendingSeek != nil
        if !loading { samplePosition() }
        let at = PlaybackSourceEdit.position(sample:clock,requested:requestedTime,loading:loading)
        let resume = (failed ? requestedPlay : trackChangePlayIntent) && !queuedAudioPause &&
            !sleepDeadlinePassed && !interruption.active && displacedIntent == nil && audioHandoff == nil
        // Clear the override first so an error on the restored item cannot
        // recursively restore it or count a custom host as an official CDN.
        editedSource = nil
        selectionChanged()
        let now = Date.now.timeIntervalSince1970
        let pictures = PlaybackReissue.routes(videoHosts,now:now)
        let sounds = PlaybackReissue.routes(audioHosts,now:now)
        guard let video = pictures.first,currentAudio == nil || !sounds.isEmpty else {
            guard let retry = PlayerRestart.Retry(item:source,scope:scope,quality:quality,mode:effectiveVideoMode,
                language:language,position:at,play:resume) else {
                finishRecovery("原线路已过期，请重新打开视频",code:0)
                return
            }
            let position = retry.position(duration:duration)
            beginPlayback(source,library:library,jump:Int(position),part:source.cid,
                          continuing:true,forcedPlay:resume,online:true,selectedEpisode:true,reloadPosition:position,retry:retry)
            return
        }
        if player.status == .failed || sound.status == .failed { discardFailedPlayers() }
        videoHosts = pictures
        audioHosts = sounds
        install(video:video,audio:sounds.first,jump:at,autoplay:resume)
        awaitCDNOutput(failed ? "临时地址无法播放，已恢复原线路" : "已恢复原播放线路")
    }
    @ObservationIgnored private var videoHosts = [URL]()
    @ObservationIgnored private var audioHosts = [URL]()
    // Repaint a paused overlay on both seek request and completion. Some
    // same-item seeks complete without a separate AVKit time-jump event.
    private var pendingSeek:UUID? {
        didSet {
            if pendingSeek != oldValue { onlineSeek = nil; seekWaiting = false; sponsorReturn = nil }
        }
    }
    @ObservationIgnored private var onlineSeek:PlaybackSeekPolicy?
    private(set) var seekWaiting = false
    var captionSeekPending:Bool { pendingSeek != nil }
    @ObservationIgnored private var requestedTime:Double = 0
    private var requestedPlay = false {
        didSet { if requestedPlay != oldValue { invalidateFoldPause() } }
    }
    @ObservationIgnored private var inlineCommand = 0
    @ObservationIgnored private var foldOwner:InlinePauseOwner?
    var currentInlineCommand:InlinePauseOwner? {
        guard let key = source?.key else { return nil }
        return InlinePauseOwner(key:key,command:inlineCommand)
    }
    private func invalidateFoldPause() {
        inlineCommand &+= 1
        foldOwner = nil
    }
    func settledInlinePlayer(collapsed:Bool,command:InlinePauseOwner) {
        guard let current = currentInlineCommand,current == command else { return }
        let active = UserDefaults.standard.bool(forKey:"pauseOnPlayerCollapse") && ready && !live &&
            !audioOnly && !inFullScreen && !inPictureInPicture && !usingProjection && !interruption.active &&
            error == nil && !storySwitching && storyPrompt == nil && owner == library?.account?.id &&
            (historyScope == nil || historyScope == library?.historyScope) &&
            !sleepDeadlinePassed
        let action = InlinePauseOwner.action(active:active,collapsed:collapsed,
            playing:player.timeControlStatus == .playing,requested:requestedPlay,
            ended:duration > 0 && clock >= duration - 0.2,owner:foldOwner,current:current)
        #if DEBUG && targetEnvironment(simulator)
        if inlineProbe,manualPosition != nil {
            if collapsed { inlineVisit = "covered" }
            else if inlineVisit == "covered" { inlineVisit = "reopened" }
        }
        #endif
        if !collapsed { foldOwner = nil }
        switch action {
        case .pause:
            pause()
            foldOwner = currentInlineCommand
            #if DEBUG && targetEnvironment(simulator)
            if inlineProbe { foldPosition = player.currentTime().seconds }
            #endif
        case .resume:
            #if DEBUG && targetEnvironment(simulator)
            if inlineProbe { unfoldPosition = player.currentTime().seconds }
            #endif
            play()
        case .none: break
        }
    }
    func discardInlinePause() { invalidateFoldPause() }
    var autoPausedByInlineCollapse:Bool { foldOwner != nil && foldOwner == currentInlineCommand }
    private(set) var source: Media? {
        didSet {
            if oldValue?.key != source?.key {
                discardPendingRemote()
                cancelSpeedGuide()
                releaseBulletScrub()
                bulletJump = nil
                enhancement.load(for:source?.key)
                requestedFlip = VideoFlip()
                if displayedFlip.enabled { applyFrame(force:true) }
                if let sleepTarget,!sleepTarget.keeps(source) { self.sleepTarget = nil }
                clearSleepPrompt()
                vibration.clear()
                vibrationFallback = nil
                surfaceWatch = SurfaceWatch()
                invalidateFoldPause()
                resetBullets()
                discardMaskReader()
                maskMetadata = nil
                dragPreview = nil
                showFeedback(nil)
            }
        }
    }
    private(set) var original: Media?
    private(set) var parts: [Part] = []
    private(set) var chapters:[Chapter] = []
    private(set) var episodeGuide = EpisodeGuide()
    var collectionTarget:CollectionSubscription.Target? {
        guard ready,!busy,!live,!audioOnly,!portraitPager,!storySwitching,storyPrompt == nil,
              let library,let source,let historyScope,owner == library.account?.id,
              historyScope == library.historyScope,!library.privacy.locked else { return nil }
        return CollectionSubscription.Target(episodeGuide,source:source,scope:historyScope,offline:offline)
    }
    private var reversedCollections:[String] = []
    private var partOrder = VideoPartOrderPolicy()
    var canReverseParts:Bool {
        guard let source,let library,!library.privacy.locked,historyScope == library.historyScope,
              owner == library.account?.id,regularEpisodes,!watchLater,!offline,!usingProjection,
              parts.count > 1,source.interactive != true,!source.bv.isEmpty else { return false }
        return parts.contains { $0.id == source.cid }
    }
    var reversedParts:Bool {
        if let order = nearbyVideoOrder,order.partBV != nil { return order.reversed }
        return canReverseParts && partOrder.contains(source?.bv ?? "")
    }
    var playbackParts:[Part] { reversedParts ? Array(parts.reversed()) : parts }
    func flipParts() {
        guard let source,canReverseParts,!busy,ready else { return }
        if nearbyVideoOrder?.partBV != nil { nearbyOrder?.reverseParts() }
        else { partOrder.flip(source.bv) }
        nextWatch = NextWatchPolicy()
        cancelPreheat()
        updateNowPlaying()
    }
    private var seasonKey:String? {
        guard let source,episodeGuide.published.count > 1 else { return nil }
        let id = episodeGuide.collectionID
        return id > 0 ? "season:\(id)" : "video:\(source.bv)"
    }
    var regularEpisodes:Bool {
        !audioOnly && !portraitPager && source?.kind == .video && source?.episode == 0
    }
    var recentSeason:Bool {
        guard regularEpisodes,let library,historyScope == library.historyScope,owner == library.account?.id else { return false }
        return library.recentSeason(episodeGuide.collectionID)
    }
    func setSeasonOrder(_ order:EpisodeGuide.Order) {
        guard regularEpisodes,let library,historyScope == library.historyScope,owner == library.account?.id else { return }
        library.setSeasonOrder(order,id:episodeGuide.collectionID)
    }
    var reversedSeason:Bool {
        if episodeGuide.collectionID > 0,let library,historyScope == library.historyScope {
            return library.descending(episodeGuide.collectionID)
        }
        guard let seasonKey else { return false }
        return reversedCollections.contains(seasonKey)
    }
    func reverseSeason() {
        if episodeGuide.collectionID > 0 {
            guard let library,historyScope == library.historyScope else { return }
            library.reverseCollection(episodeGuide.collectionID)
            return
        }
        guard let seasonKey else { return }
        if let index = reversedCollections.firstIndex(of:seasonKey) {
            reversedCollections.remove(at:index)
        } else {
            reversedCollections.append(seasonKey)
            if reversedCollections.count > 128 { reversedCollections.removeFirst() }
        }
    }
    var episodeSwipeID:UUID? {
        guard inFullScreen,ready,!busy,!live,!offline,!audioOnly,!watchLater,!portraitPager,
              !usingProjection,!controlsLocked,!inPictureInPicture,!requestingPicture,!storySwitching,
              storyPrompt == nil,story == nil,!interruption.active,error == nil,playlist.isEmpty,
              let source,source.episode == 0,source.interactive != true,episodeGuide.canSwipe,
              let library,owner == library.account?.id,historyScope == library.historyScope,
              library.activeVideo === self,!library.privacy.locked,
              UserDefaults.standard.object(forKey:"collectionSwipeSwitchEnabled") as? Bool != false else { return nil }
        return iteration
    }
    @ObservationIgnored private var episodeOffset:Double = 0
    func slideEpisode(_ offset:Double) {
        guard episodeOffset != offset else { return }
        episodeOffset = offset
        applyFrame(force:true)
    }
    private(set) var busy = false
    private(set) var buffering = false
    private(set) var playing = false
    private(set) var ready = false
    private(set) var offline = false
    private(set) var abLoop = AbLoop()
    @ObservationIgnored private var deferredLoopEnd:AbLoopPolicy.DeferredEnd?
    // Retry, fullscreen Reload and leaving a cached copy are distinct from
    // a replay, a new queue item, or a part chosen by the user.
    private struct PartReload {
        let target:SponsorDraftTarget
        let scope:HistoryScope
        let position:Double
        let loop:AbLoop
        var cursor:SponsorCursor
    }
    @ObservationIgnored private var pendingPartReload:PartReload?
    @ObservationIgnored private var retryPoint:PlayerRestart.Retry?
    private(set) var sponsorSegments: [SponsorSegment] = []
    private(set) var sponsorBehaviors: [String: SponsorBehavior] = [:]
    @ObservationIgnored private var sponsorCursor = SponsorCursor()
    @ObservationIgnored private var sponsorMemory = SponsorDraftMemory()
    @ObservationIgnored private var remoteSegments: [SponsorSegment] = []
    @ObservationIgnored private var sponsorConfig = SponsorBlockConfig()
    // Keep server identity, imports and configuration comparisons on the
    // original settings. Resolve the creator override once per library read.
    private var whitelistedSponsorConfig:SponsorBlockConfig?
    private var sponsorPlaybackConfig:SponsorBlockConfig { whitelistedSponsorConfig ?? sponsorConfig }
    var sponsorWhitelisted:Bool { whitelistedSponsorConfig != nil }
    private func applySponsorWhitelist(_ enabled:Bool) {
        whitelistedSponsorConfig = enabled ? sponsorConfig.applyingWhitelist(true) : nil
        let config = sponsorPlaybackConfig
        sponsorBehaviors = Dictionary(uniqueKeysWithValues:SponsorBlock.categories.map { ($0.key,config.behavior($0.key)) })
    }
    private(set) var sponsorMutedRow:SponsorSegment?
    private(set) var sponsorMuted = false
    private(set) var sponsorTracks: [SponsorSegment] = []
    private(set) var sponsorColors:[String:String] = [:]
    var draftTarget: SponsorDraftTarget? {
        guard let historyScope,historyScope == library?.historyScope,let source,
              !source.bv.isEmpty,source.cid > 0,!live else { return nil }
        return SponsorDraftTarget(session:historyScope.session,bv:source.bv,cid:source.cid)
    }
    // Separate from the per-part draft key: leaving and returning to the same
    // part can restore text, but must not accept the old editor's HTTP reply.
    var sponsorEditorVisit:UUID { iteration }
    func restoreSponsor(_ target:SponsorDraftTarget) -> [SponsorFields]? {
        guard target == draftTarget else { return nil }
        return sponsorMemory.restore(for:target,now:ProcessInfo.processInfo.systemUptime)
    }
    func rememberSponsor(_ rows:[SponsorFields],target:SponsorDraftTarget) {
        guard target == draftTarget else { return }
        sponsorMemory.remember(rows,for:target,now:ProcessInfo.processInfo.systemUptime)
    }
    func submittedSponsor(_ target:SponsorDraftTarget,posted:[SponsorSegment]) {
        guard target == draftTarget else { return }
        sponsorMemory = SponsorDraftMemory()
        remoteSegments += posted
        refreshSponsor()
    }
    @ObservationIgnored private var previewOwner:UUID?
    var canPreviewSponsor:Bool {
        guard ready,firstFrame,!busy,!audioOnly,!live,!storySwitching,storyPrompt == nil,
              !inPictureInPicture,!requestingPicture,!usingProjection,!player.isExternalPlaybackActive,
              !interruption.active,displacedIntent == nil,error == nil,let library,library.activeVideo === self,
              !library.privacy.locked,!library.showLogin,historyScope == library.historyScope,
              UIApplication.shared.applicationState == .active,player.currentItem?.status == .readyToPlay,
              draftTarget != nil else { return false }
        return true
    }
    // The editor owns only the current request. Explicit user transport
    // controls and new media take precedence; finishing never calls play().
    func previewSponsor(_ plan:SponsorPreviewPolicy) async -> String? {
        guard !Task.isCancelled,canPreviewSponsor,previewOwner == nil,draftTarget == plan.target,
              pendingSeek == nil,let length = SponsorBlockContribution.ms(duration),plan.end <= length,
              let main = player.currentItem else { return "当前播放状态暂时无法预览" }
        let version = iteration
        let wasPlaying = requestedPlay || player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        previewOwner = plan.id
        dismissSponsorSkip()
        sponsorMarker = nil
        sponsorCursor.endMute()
        applySponsorMute()
        func belongs() -> Bool {
            previewOwner == plan.id && iteration == version && player.currentItem === main &&
                draftTarget == plan.target
        }
        defer {
            if previewOwner == plan.id {
                let same = belongs()
                previewOwner = nil
                if same {
                    samplePosition()
                    sponsorCursor.seek(clock,rows:sponsorSegments)
                    if !wasPlaying { pause() }
                }
            }
        }
        if plan.lead < plan.start {
            movePlayhead(Double(plan.lead)/1000,automatic:true)
            if player.rate == 0 && clock < duration-0.2 { play() }
            let began = ProcessInfo.processInfo.systemUptime
            waitForStart: while belongs(),canPreviewSponsor,!Task.isCancelled {
                let position = SponsorBlockContribution.ms(main.currentTime().seconds)
                switch plan.step(position:position,pending:pendingSeek != nil,
                                  elapsed:ProcessInfo.processInfo.systemUptime-began) {
                case .timeout: return "预览等待视频加载超时"
                case .jump: break waitForStart
                case .wait:
                    do { try await Task.sleep(for:.milliseconds(80)) } catch { return nil }
                }
            }
        }
        guard belongs(),canPreviewSponsor,!Task.isCancelled else { return nil }
        movePlayhead(Double(plan.end)/1000,automatic:true)
        // A normal play() at the final frame means replay from zero. Leave
        // a preview of a tail cut on the true last frame instead.
        if player.rate == 0 && clock < duration-0.2 { play() }
        let jumped = ProcessInfo.processInfo.systemUptime
        while belongs(),canPreviewSponsor,!Task.isCancelled,pendingSeek != nil {
            if ProcessInfo.processInfo.systemUptime-jumped >= 8 { return "预览等待视频加载超时" }
            do { try await Task.sleep(for:.milliseconds(80)) } catch { return nil }
        }
        guard belongs(),canPreviewSponsor,!Task.isCancelled else { return nil }
        do { try await Task.sleep(for:.milliseconds(1250)) } catch { return nil }
        return belongs() ? "预览结束，可继续调整片段" : nil
    }
    private(set) var sponsorMarker: SponsorSegment?
    private(set) var lastSponsorSkip: SponsorSegment?
    private(set) var lastSponsorSavedSeconds = 0
    @ObservationIgnored private var sponsorMessage:Task<Void,Never>?
    private func dismissSponsorSkip() {
        sponsorMessage?.cancel()
        sponsorMessage = nil
        lastSponsorSkip = nil
        lastSponsorSavedSeconds = 0
    }
    func sponsorPrompt(_ kind:SponsorPlaybackPrompt.Kind) -> SponsorPlaybackPrompt? {
        guard let target = draftTarget,sponsorConfig.enabled,ready,!busy,!live,!audioOnly,
              !scrubbingTimeline,partSelection == nil,
              previewOwner == nil,!storySwitching,storyPrompt == nil,error == nil,!controlsLocked,
              !usingProjection,!dlna.active,!dlna.busy,!inPictureInPicture,!requestingPicture,
              let library,!library.privacy.locked,!library.showLogin,library.activeVideo === self,
              owner == library.account?.id else { return nil }
        var prompt = SponsorPlaybackPrompt.resolve(kind,target:target,playback:iteration,seek:seekRevision,
            rewind:sponsorCursor.rewindRevision,undo:lastSponsorSkip,offer:sponsorMarker,
            seeking:pendingSeek != nil,rows:sponsorSegments,config:sponsorPlaybackConfig,muted:sponsorMutedRow)
        prompt?.feedbackRevision = sponsorFeedback.revision
        return prompt
    }
    func performSponsor(_ action:SponsorPlaybackPrompt.Action,prompt:SponsorPlaybackPrompt) {
        guard UIApplication.shared.applicationState == .active,sponsorConfig == SponsorBlock.config(),
              prompt.accepts(action,current:sponsorPrompt(prompt.kind),position:player.currentTime().seconds) else { return }
        switch action {
        case .undo:undoSponsorSkip()
        case .dismissUndo:dismissSponsorSkip()
        case .unmute:
            sponsorCursor.suppressForSession(prompt.row)
            applySponsorMute()
            if !sponsorMuted { showFeedback(.message("已解除本段静音","speaker.wave.2.fill")) }
        case .skip:skipSponsorNow()
        case .watch:
            // Closing the offer is local. Do not seek, record a skip, vote or send a view ping.
            sponsorCursor.consume(prompt.row,behavior:.manual)
            sponsorMarker = nil
        case .vote(let up):
            guard let revision = prompt.feedbackRevision,prompt.row.allowsFeedback(offline:offline) else { return }
            if voteSponsor(up,row:prompt.row,revision:revision),prompt.kind == .undo { dismissSponsorSkip() }
        }
    }
    @ObservationIgnored private var sponsorReturn:SponsorUndoPolicy.Return?
    func undoSponsorSkip() {
        guard let row = lastSponsorSkip,sponsorSegments.contains(row),ready,!busy,!live,error == nil,
              !interruption.active,displacedIntent == nil,!usingProjection,!dlna.active,!dlna.busy,
              !player.isExternalPlaybackActive,!scrubbingTimeline,partSelection == nil,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id else { return }
        // Use the ordinary two-track seek path. It silences the old audio
        // anchor until the picture reaches the user's requested location.
        movePlayhead(row.start,automatic:false,undoing:row)
    }
    private func finishSponsorReturn(_ ticket:UUID,finished:Bool) {
        guard let action = sponsorReturn,pendingSeek == ticket,
              let arrived = action.arrival(ticket:ticket,revision:sponsorFeedback.revision,
                  actual:player.currentTime().seconds,finished:finished),
              sponsorSegments.contains(action.row),ready,error == nil,!usingProjection,
              !inPictureInPicture,!requestingPicture,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              UIApplication.shared.applicationState == .active,let library,library.activeVideo === self,
              !library.privacy.locked,!library.showLogin,historyScope == library.historyScope else { return }
        showFeedback(.message(arrived ? "已撤销跳过，回到片段起点" : "已取消本段自动跳过，未确认是否回到起点",
                              arrived ? "arrow.uturn.backward" : "exclamationmark.circle"))
    }
    @ObservationIgnored private var sponsorWork: Task<Void,Never>?
    @ObservationIgnored private var sponsorFetchPending = false
    private(set) var sponsorFeedback = SponsorFeedbackSession()
    func invalidateSponsorFeedback() { sponsorFeedback.invalidate() }
    private var fadeSeconds: Int {
        SleepTimer.normalizeFade(UserDefaults.standard.object(forKey: "sleepFade") as? Int ?? SleepTimer.defaultFade)
    }
    private var fadeEnabled: Bool {
        UserDefaults.standard.object(forKey: "sleepFadeOn") as? Bool ?? true
    }
    private var localCopy: SavedVideo?
    private(set) var clock = 0.0
    private(set) var duration = 0.0
    private(set) var quality = 0
    private(set) var rate: Float = 1
    private(set) var heldRate = HeldRate()
    private var speedGuide = SpeedLockGuide()
    @ObservationIgnored private var speedGuideTimer:Task<Void,Never>?
    private(set) var volume:Float = 1
    private(set) var countdown: Date?
    private(set) var sleepMinutes:Int?
    @ObservationIgnored private var sleepClock:SleepTimer.Countdown?
    @ObservationIgnored private var sleepAlarm:Task<Void,Never>?
    @ObservationIgnored private var sleepPausedPlayer:UUID?
    private var sleepTarget:SleepTimer.Target?
    var afterCurrent:Bool { sleepTarget != nil }
    let subtitles = CaptionSession()
    private(set) var heat:ProgressHeat?
    private(set) var highlights:[Double] = []
    private(set) var jumpSuggestion:NextHighlight?
    @ObservationIgnored private var suggestionTimer:Task<Void,Never>?
    // PortraitPageSupplement. Keep one successful curve in the current transport,
    // separate from whether the current host is displaying it.
    @ObservationIgnored private var heatCache:(key:String,scope:HistoryScope,curve:ProgressHeat,density:BulletWindow.Source?,milliseconds:Int?)?
    @ObservationIgnored private var heatDensitySource:BulletWindow.Source?
    @ObservationIgnored private var heatOperation = UUID()
    var heatKey:String {
        guard ready,!audioOnly,!live,!storySwitching,let item = source,
              item.cid > 0,duration.isFinite,duration > 0,duration <= 86400 else { return "" }
        return "\(iteration)-\(item.key)-\(item.bv)-\(item.aid)-\(offline || localCopy != nil)"
    }
    private func refreshHighlights() {
        highlights = heat?.peaks(duration:duration,chapters:chapters) ?? []
    }
    private func canReadDensity(_ identity:BulletWindow.Source) -> Bool {
        identity == permittedBulletSource && !(bulletWindow.source == identity && bulletWindow.stopped)
    }
    func loadHeat(_ key:String,portraitCache:PortraitHeatMemory.Store? = nil,
                  portraitOwner:(@MainActor @Sendable () -> Bool)? = nil) async {
        // A detail task may finish while this player is on loan to the pager.
        // Neither host may invalidate the next owner's load, even on disable.
        guard !Task.isCancelled,portraitOwner?() ?? !portraitPager,
              key.isEmpty || key == heatKey else { return }
        let operation = UUID()
        heatOperation = operation
        if !key.isEmpty,let cached = heatCache,cached.key == key,
           cached.scope == historyScope,cached.scope == library?.historyScope,
           cached.density.map({ canReadDensity($0) && cached.milliseconds == PortraitHeatMemory.milliseconds(duration) }) ?? true {
            heatDensitySource = cached.density
            if let portraitCache,let item = source,!offline,localCopy == nil,
               let part = PortraitHeatMemory.Key(scope:cached.scope,bv:item.bv,cid:item.cid,aid:item.aid) {
                portraitCache.curves.remember(cached.curve,key:part,duration:duration,density:cached.density != nil,complete:true)
            }
            heat = cached.curve
            refreshHighlights()
            return
        }
        if let jumpSuggestion,highlights.contains(jumpSuggestion.time) { clearJumpSuggestion() }
        heat = nil
        highlights = []
        heatDensitySource = nil
        guard !key.isEmpty,let item = source,let scope = historyScope,scope == library?.historyScope else { return }
        heatCache = nil
        #if DEBUG && targetEnvironment(simulator)
        if testingMedia || BranchPreview.enabled { return }
        #endif
        let current:@MainActor @Sendable () -> Bool = { [weak self] in
            guard let self,!Task.isCancelled,self.heatOperation == operation,key == self.heatKey,
                  self.historyScope == scope,self.library?.historyScope == scope else { return false }
            return portraitOwner?() ?? !self.portraitPager
        }
        let total = duration
        let copy = localCopy
        guard !offline || copy != nil else { return }
        let part = !offline && copy == nil && portraitCache != nil
            ? PortraitHeatMemory.Key(scope:scope,bv:item.bv,cid:item.cid,aid:item.aid) : nil
        if let part,let portraitCache,current() {
            let currentSource = bulletSource
            let allowed = currentSource.map { $0.cid == item.cid && canReadDensity($0) } ?? false
            if let hit = portraitCache.curves.lookup(part,duration:total,allowDensity:allowed) {
                // The cache contains no old segment/request tokens. Attach
                // fallback density to this visit's read permission only.
                heatDensitySource = hit.density ? currentSource : nil
                heatCache = (key,scope,hit.curve,heatDensitySource,hit.densityMS)
                heat = hit.curve
                refreshHighlights()
                return
            }
        }
        // Give the player and its current segment priority.
        do { try await Task.sleep(for:.milliseconds(750)) } catch { return }
        guard current() else { return }
        var result:ProgressHeat?
        var densitySource:BulletWindow.Source?
        var complete = true
        if !offline,copy == nil {
            do { result = try await Service.shared.progressHeat(item,duration:total) }
            catch { if Danmaku.stopRequests(error) { return } }
        }
        guard current() else { return }
        if result == nil {
            guard let identity = bulletSource,identity.cid == item.cid,canReadDensity(identity) else { return }
            densitySource = identity
            do {
                (result,complete) = try await Self.density(identity,duration:total,local:copy) { [weak self] section in
                    guard let self,current(),self.canReadDensity(identity) else { return .blocked }
                    return self.bulletWindow.densitySegment(identity,index:section,now:ProcessInfo.processInfo.systemUptime)
                }
            } catch {
                if current(),!identity.offline,canReadDensity(identity) {
                    noteBulletRefusal(error,target:identity)
                }
                return
            }
            guard canReadDensity(identity) else { return }
        }
        guard current(),let result else { return }
        heatDensitySource = densitySource
        if complete {
            let ms = densitySource == nil ? nil : PortraitHeatMemory.milliseconds(total)
            heatCache = (key,scope,result,densitySource,ms)
            if let part {
                portraitCache?.curves.remember(result,key:part,duration:total,density:densitySource != nil,complete:true)
            }
        }
        heat = result
        refreshHighlights()
    }
    private nonisolated static func density(_ target:BulletWindow.Source,duration:Double,local:SavedVideo?,
        segment:@MainActor @Sendable (Int) -> BulletWindow.DensitySegment) async throws -> (ProgressHeat?,Bool) {
        guard var bins = DanmakuDensity(duration:duration) else { return (nil,false) }
        let count = CacheInventory.count(duration:Int(ceil(duration)))
        var complete = true
        // Reduce each segment immediately so long videos don't retain every comment.
        for section in 1...count {
            try Task.checkCancellation()
            var existing = await segment(section)
            // Let the active timeline finish its own request. A timeout is a
            // temporary gap, never permission for a duplicate or a cache hit.
            for _ in 0..<20 {
                guard case .pending = existing else { break }
                try await Task.sleep(for:.milliseconds(100))
                existing = await segment(section)
            }
            let rows:[Bullet]
            switch existing {
            case .blocked: return (nil,false)
            case .pending,.cooldown: complete = false; continue
            case .ready(let cached): rows = cached
            case .missing:
                do {
                    try Task.checkCancellation()
                    if let local {
                        rows = try await CacheTransfer.bullets(local,segment:section)
                    } else {
                        guard !target.offline,let scope = target.scope else { return (nil,false) }
                        let data = try await Service.shared.segment(cid:target.cid,number:section,scope:scope,requireWeights:false)
                        try Task.checkCancellation()
                        rows = try Danmaku.parseOnline(data)
                    }
                } catch {
                    try Task.checkCancellation()
                    if Danmaku.stopRequests(error) { throw error }
                    complete = false
                    continue
                }
            }
            try Task.checkCancellation()
            for row in rows { bins.add(row.start) }
        }
        return (bins.heat,complete)
    }
    private func clearJumpSuggestion() {
        suggestionTimer?.cancel()
        suggestionTimer = nil
        jumpSuggestion = nil
    }
    var tapPlaybackIntent:Bool { requestedPlay && !interruption.active && displacedIntent == nil }
    func doubleTapSeek(_ seconds:Int,custom:Bool) {
        guard ready,!live,!controlsLocked,!inPictureInPicture,storyPrompt == nil,!storySwitching else { return }
        seek(clock + Double(seconds))
        guard custom,seconds > 0,UserDefaults.standard.object(forKey:"jumpSuggestion") as? Bool != false,
              let candidate = NextHighlight.after(clock,duration:duration,peaks:highlights,chapters:chapters) else { return }
        jumpSuggestion = candidate
        suggestionTimer = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(3200)) } catch { return }
            self?.jumpSuggestion = nil
        }
    }
    func acceptJump(_ candidate:NextHighlight) {
        guard candidate == jumpSuggestion,ready,!controlsLocked,!inPictureInPicture,
              storyPrompt == nil,!storySwitching,candidate.time > clock,candidate.time < duration else { return }
        seek(candidate.time)
    }
    private(set) var commandCards = CommandDanmakuSession()
    private(set) var commandContacts = CommandDanmaku.Contacts()
    func beginCommandGesture() -> UUID { commandContacts.begin() }
    func endCommandGesture(_ token:UUID) { commandContacts.end(token) }
    func commandVisit(custom:Bool) -> CommandDanmaku.Visit? {
        guard let source = commandSource,let detail = seat.detail,!commandContacts.held,
              !busy,dragPreview == nil,!dlna.active,!dlna.busy,!awaitingPortraitOutput,
              !portraitPager,!seekWaiting,selectedBullet == nil else { return nil }
        return .init(source:source,detail:detail,output:outputRevision,input:commandContacts.revision,
                     seek:seekRevision,full:inFullScreen,custom:custom)
    }
    var commandSource:BulletWindow.Source? {
        guard ready,firstFrame,!live,!audioOnly,!offline,!inPictureInPicture,!requestingPicture,
              !bulletScrubbing,!controlsLocked,!storySwitching,storyPrompt == nil,!portraitClean,error == nil,
              !usingProjection,!player.isExternalPlaybackActive,!bulletWindow.stopped,
              let identity = activeBulletSource,!identity.offline,identity == commandCards.source,
              !commandCards.items.isEmpty,let library,library.activeVideo === self,!library.privacy.locked,
              UserDefaults.standard.object(forKey:"dmInteractiveCommands") as? Bool != false
        else { return nil }
        return identity
    }
    func dismissCommand(_ item:CommandDanmaku,source:BulletWindow.Source) {
        guard commandSource == source,commandCards.contains(item) else { return }
        commandCards.close(item)
    }
    func applyCommandVote(_ value:DynamicVote,to item:CommandDanmaku,visit:CommandDanmaku.Visit) -> Bool {
        guard !Task.isCancelled,commandCards.allows(item,from:visit,current:commandVisit(custom:visit.custom),
              touchAt:bulletMediaTime),let library,let scope = visit.source.scope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return false }
        let receipt = library.commandBallots.state(CommandBallots.Key(item,source:visit.source))
        return commandCards.applyVote(value,to:item,receipt:receipt)
    }
    func submitCommand(_ item:CommandDanmaku,option:CommandDanmaku.Option,visit:CommandDanmaku.Visit) async {
        let origin = visit.source
        guard commandCards.allows(item,from:visit,current:commandVisit(custom:visit.custom)),
              let library,let key = CommandBallots.Key(item,source:origin),
              key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !UserDefaults.standard.bool(forKey:"privateMode"),library.commandBallots.state(key) == nil,
              commandCards.begin(item,option) else { return }
        guard let token = library.commandBallots.begin(key) else {
            commandCards.finish(item,accepted:nil)
            return
        }
        do {
            try await Service.shared.submitCommand(item,option:option,source:origin)
        } catch {
            let handled = library.commandBallots.finish(key,token:token,rejected:!(error is CommandBallots.Unconfirmed))
            guard commandCards.source == origin else { return }
            commandCards.finish(item,accepted:nil)
            if handled,commandVisit(custom:visit.custom) == visit,!(error is CancellationError) {
                notice = error.localizedDescription
            }
            return
        }
        let handled = library.commandBallots.finish(key,token:token,choices:[option.id])
        guard commandCards.source == origin else { return }
        commandCards.finish(item,accepted:handled ? option : nil)
        guard handled,item.kind == .grade,commandSource == origin else { return }
        // The POST only acknowledges the score. Never reuse old totals or
        // discard the accepted score if the authenticated reload fails.
        let updated = try? await Service.shared.danmakuMetadata(cid:origin.cid,aid:origin.aid,scope:key.scope)
        guard commandCards.source == origin,library.commandBallots.state(key)?.choices == [option.id] else { return }
        if !commandCards.refresh(item,from:updated?.cards ?? []),commandVisit(custom:visit.custom) == visit {
            notice = "已评分，暂时无法取得最新统计"
        }
    }
    // User-triggered read only. A missing personal selection may mean the
    // server's read replica has not seen the POST yet. Never repeat it here.
    func queryCommand(_ item:CommandDanmaku,visit:CommandDanmaku.Visit) async {
        guard commandCards.allows(item,from:visit,current:commandVisit(custom:visit.custom)),
              let library,let key = CommandBallots.Key(item,source:visit.source),
              key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !UserDefaults.standard.bool(forKey:"privateMode"),
              let token = library.commandBallots.begin(key,reading:true) else { return }
        var choices:Set<Int>?
        var rows:[CommandDanmaku] = []
        do {
            if key.grade {
                rows = try await Service.shared.danmakuMetadata(cid:key.cid,aid:key.aid,scope:key.scope).cards
                if let score = CommandDanmakuSession.gradeReceipt(item,from:rows)?.selection { choices = [score] }
            } else {
                let data = try await Service.shared.scopedRequest(.getVoteInfo,["vote_id":String(key.id)],scope:key.scope)
                if let value = DynamicVoteRules.payload(data).resolved,value.voted,
                   VideoCommentHeaderPolicy.usable(value,id:key.id) { choices = Set(value.myVotes) }
            }
        } catch { choices = nil }
        guard library.commandBallots.finish(key,token:token,choices:choices),
              commandCards.source == visit.source else { return }
        if choices != nil,key.grade { commandCards.acceptGrade(item,from:rows) }
        guard !Task.isCancelled,commandVisit(custom:visit.custom) == visit else { return }
        notice = choices == nil ? "暂未查到本人结果，请稍后再查询" : (key.grade ? "已查到本人的评分" : "已查到本人的投票")
    }
    private(set) var bullets = BulletSnapshot()
    private(set) var bulletReplay:UInt = 0
    private(set) var bulletJump:DanmakuExplicitJump?
    private var bulletScrub:DanmakuSeekScrub?
    private(set) var bulletScrubRevision:UInt = 0
    private var scrubOwner:DanmakuSeekScrub.Owner {
        .init(session:iteration,pair:failurePair,media:source?.key,scope:historyScope,revision:seekRevision)
    }
    var bulletScrubbing:Bool { bulletScrub?.owner == scrubOwner }
    func ownsBulletScrub(_ token:UUID) -> Bool {
        bulletScrub?.accepts(token,owner:scrubOwner) == true
    }
    func beginBulletScrub() -> UUID {
        choosingCDN = nil
        let claim = DanmakuSeekScrub(owner:scrubOwner)
        if bulletScrub != nil { dragPreview = nil }
        bulletScrub = claim
        bulletScrubRevision &+= 1
        bulletJump = nil
        invalidateBulletTouch()
        return claim.id
    }
    private func releaseBulletScrub() {
        guard bulletScrub != nil else { return }
        bulletScrub = nil
        bulletScrubRevision &+= 1
        dragPreview = nil
    }
    func endBulletScrub(_ token:UUID) {
        // movePlayhead consumes the token before moving the window. Only a
        // cancelled drag should reopen it at AVPlayer's actual position.
        guard ownsBulletScrub(token) else { return }
        releaseBulletScrub()
        guard ready,error == nil,!audioOnly,!live,!inPictureInPicture,
              !dlna.active,!usingProjection,library?.privacy.locked == false else { return }
        fetchBullets(discontinuity:true)
    }
    private func replayCurrentItem() {
        consumedCuts = []
        movePlayhead(0,automatic:false,replay:true)
        startPlaying(restartAtEnd:false)
    }
    var bulletChrome = BulletChrome()
    var chapterReservation:ChapterBar.Reservation?
    func reservedChapterHeight(_ side:ChapterBar.Edge) -> CGFloat {
        guard !portraitPager,!live,!audioOnly,!inPictureInPicture,!requestingPicture,
              !dlna.active,!usingProjection,!chapters.isEmpty else { return 0 }
        return chapterReservation?.inset(side,key:source?.key,full:inFullScreen) ?? 0
    }
    private(set) var bulletHits = BulletHitMap()
    var selectedBullet:BulletSelection? {
        didSet {
            if oldValue != nil && selectedBullet == nil { bulletHits = BulletHitMap() }
        }
    }
    func invalidateBulletProjection() {
        poolFocus = nil
        invalidateBulletTouch()
    }
    func invalidateBulletTouch() {
        // Pending recognizers compare map identity. Detached canvases can
        // finish a draw but cannot write into the replacement map.
        if selectedBullet != nil { selectedBullet = nil }
        else { bulletHits = BulletHitMap() }
    }
    private(set) var resumeNotices = PlaybackResumeNoticePolicy()
    private var resumeOrigin:PlaybackResumeNoticePolicy.Origin? {
        guard let library,!library.privacy.locked,let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),let source,
              source.kind == .video,source.episode == 0,source.cid > 0,source.interactive != true,
              !portraitPager,!offline,!audioOnly,!watchLater else { return nil }
        return .init(token:iteration,scope:scope,bv:source.bv,cid:source.cid)
    }
    var canShowResumeNotice:Bool {
        guard let current = resumeOrigin,current == resumeNotices.origin,
              partSelection == nil,!awaitingPartOutput,pendingSeek == nil,audioSeek == nil,
              library?.activeVideo === self,seat.ownsDetail,ready,firstFrame,!busy,error == nil,
              !inPictureInPicture,!requestingPicture,!controlsLocked,!storySwitching,storyPrompt == nil,
              !usingProjection,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              !UserDefaults.standard.bool(forKey:"privateMode"),
              UserDefaults.standard.object(forKey:"remember") as? Bool != false else { return false }
        return true
    }
    private func readLastPart(_ info:Wire,history:Bool) {
        let defaults = UserDefaults.standard
        guard let origin = resumeOrigin,origin.scope.primary > 0,history || !origin.scope.separate,
              !defaults.bool(forKey:"privateMode"),defaults.object(forKey:"remember") as? Bool != false,
              defaults.object(forKey:"cloudResume") as? Bool != false,
              defaults.object(forKey:PlaybackResumeNoticePolicy.key) as? Bool != false,
              let cid = info["last_play_cid"].actionCount.intValue,cid > 0 else { return }
        resumeNotices.metadata(cid,parts:parts.map(\.id),for:origin)
    }
    func resumePartDelay(_ notice:PlaybackResumeNoticePolicy.PartNotice,voiceOver:Bool) -> Double {
        resumeNotices.remaining(notice,now:ProcessInfo.processInfo.systemUptime,voiceOver:voiceOver)
    }
    func resumeWelcomeDelay(_ notice:PlaybackResumeNoticePolicy.Welcome) -> Double {
        resumeNotices.remaining(notice,now:ProcessInfo.processInfo.systemUptime)
    }
    func dismissResumePart(_ notice:PlaybackResumeNoticePolicy.PartNotice) { resumeNotices.dismiss(notice) }
    func clearResumeWelcome(_ notice:PlaybackResumeNoticePolicy.Welcome) { resumeNotices.clear(notice) }
    func openResumePart(_ notice:PlaybackResumeNoticePolicy.PartNotice) {
        guard canShowResumeNotice,let library,resumeOrigin == notice.origin,resumeNotices.part == notice,
              UserDefaults.standard.object(forKey:PlaybackResumeNoticePolicy.key) as? Bool != false,
              UserDefaults.standard.object(forKey:"cloudResume") as? Bool != false,
              parts.indices.contains(notice.number-1),parts[notice.number-1].id == notice.cid,
              let source,source.bv == notice.origin.bv,notice.cid != source.cid else { return }
        resumeNotices.dismiss(notice)
        start(source,library:library,part:notice.cid,continuing:true,selectedEpisode:true)
    }
    private(set) var resumeSuggestion: ResumeSuggestion?
    var suggestion: (cid: Int, position: Int)? {
        resumeSuggestion.map { (cid: $0.cid, position: $0.positionMs / 1000) }
    }
    private(set) var errorCode = 0
    private(set) var offlineRetry = false
    private(set) var storyPrompt: StoryQuestion? {
        didSet { if storyPrompt != nil { controlsLocked = false } }
    }
    private(set) var storySeconds: Int?
    private(set) var storySwitching = false
    private(set) var storyIssue:String?
    private(set) var choiceFailure:String?
    private(set) var story:StoryGraph?
    @ObservationIgnored private var branchWork:Task<Void,Never>?
    @ObservationIgnored private var storyDeadline:TimeInterval?
    private var storyPresentation = StoryPresentation()
    @ObservationIgnored private var storyPauseVersion:UInt = 0
    @ObservationIgnored private var promptPauseVersion:UInt = 0
    @ObservationIgnored private var resumeAfterQuestion = false
    private var stage = "start"
    var detailConfirmed:Bool {
        !offline && !live && source != nil && stage != "start" && stage != "view" &&
            historyScope == library?.historyScope && owner == library?.account?.id
    }
    var playlist:[Media] = []
    private var nearbyOrder:NearbyVideoOrder?
    @ObservationIgnored private var nearbyBackward = false
    var nearbyVideoOrder:NearbyVideoOrder? {
        guard let order = nearbyOrder,let source,let library,!audioOnly,!live,!offline,!portraitPager,
              !library.privacy.locked,historyScope == library.historyScope,owner == library.account?.id,
              order.owns(source,entries:playlist,scope:library.historyScope) else { return nil }
        return order
    }
    var playbackCompletion:CompletionChoice { nearbyVideoOrder?.completion ?? CompletionChoice.current() }
    // Called after the receiver starts this new transport but before it
    // hands the seat to the ordinary detail page. Never import account lists.
    func restoreNearbyOrder(_ video:NearbyPolicy.Video) {
        guard nearbyOrder == nil,video.mediaType == "video",video.valid,!audioOnly,
              let queue = video.queue,queue.items.count > 1,let library,let scope = historyScope,
              library.activeVideo === self,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked,!UserDefaults.standard.bool(forKey:"privateMode"),
              let source,source.bv.lowercased() == video.bvid.lowercased(),source.cid == video.cid,
              queue.items.allSatisfy({ !$0.isBangumi }) else { return }
        if playlist.isEmpty {
            guard queue.items.allSatisfy({ $0.bvid.lowercased() == video.bvid.lowercased() }) else { return }
        } else {
            guard playlist.count == queue.items.count,playlist.indices.allSatisfy({ i in
                let item = queue.items[i]
                return item.bvid.lowercased() == playlist[i].bv.lowercased() &&
                    (item.cid == playlist[i].cid || (i == queue.currentIndex && item.cid == 0))
            }) else { return }
        }
        guard let order = NearbyVideoOrder(scope:scope,video:source,entries:playlist,parts:queue.items.map(\.cid),
                                          index:queue.currentIndex,mode:queue.playMode,external:queue.isExternal,
                                          origin:queue.externalSource) else { return }
        nearbyOrder = order
        watchLater = order.origin == .watchLater
        if order.partBV != nil,!parts.isEmpty { resolveNearbyParts(source) }
    }
    private func resolveNearbyParts(_ media:Media) {
        guard var order = nearbyOrder,order.partBV != nil else { return }
        guard order.partBV == media.bv,order.resolveParts(parts.map(\.id)) else {
            discardNearbyOrder()
            return
        }
        nearbyOrder = order
    }
    func reinstateNearbyOrder(_ saved:NearbyVideoOrder?) {
        guard nearbyOrder == nil,let saved,let library,let source,
              library.activeVideo === self,!audioOnly,!offline,!portraitPager,
              historyScope == library.historyScope,owner == library.account?.id,
              !library.privacy.locked,!UserDefaults.standard.bool(forKey:"privateMode"),
              saved.owns(source,entries:playlist,scope:library.historyScope) else { return }
        nearbyOrder = saved
        watchLater = saved.origin == .watchLater
        if !parts.isEmpty { resolveNearbyParts(source) }
    }
    func discardNearbyOrder() {
        guard let order = nearbyOrder else { return }
        if order.partBV == nil,playlist.map(\.key) == order.keys {
            playlist = []
            if order.origin == .watchLater { watchLater = false }
        }
        nearbyOrder = nil
    }
    private func nearbyStep(next:Bool = true,automatic:Bool = true) -> CompletionChoice.Action? {
        guard nearbyOrder != nil else { return nil }
        guard let order = nearbyVideoOrder,!interacting else { return .stop }
        let prefs = UserDefaults.standard
        let auto = prefs.bool(forKey:order.origin == .none ? "continueParts" : "continueList")
        return order.step(next:next,automatic:automatic,mode:playbackCompletion,allowAuto:auto)
    }
    @ObservationIgnored private var queueRevision:UUID?
    @ObservationIgnored private var previousQueueKey:String?
    @ObservationIgnored private var queuePartOrigin:String?
    @ObservationIgnored private var obsoleteQueuePart:Media?
    var upcoming:VideoUpNext {
        guard canShowDrawer,let library else { return VideoUpNext() }
        return library.videoQueue
    }
    var recommendations:[Media] = []
    @ObservationIgnored private var displacedIntent:Bool?
    var relatedPlaybackIntent:Bool { (displacedIntent ?? requestedPlay) && !interruption.active && error == nil }
    private func giveWay() {
        // A child can appear one transition before its parent's onDisappear.
        // Preserve what the parent was doing, silence both tracks immediately.
        let resume = relatedPlaybackIntent
        pause()
        displacedIntent = resume
        resetBullets()
    }
    var canShowDrawer:Bool {
        guard let source,let library else { return false }
        return nearbyOrder == nil && !portraitPager && !audioOnly && !offline && !live && !usingProjection && !watchLater && playlist.isEmpty &&
            !library.privacy.locked && historyScope == library.historyScope && owner == library.account?.id &&
            source.episode == 0 && source.interactive != true && story == nil && storyPrompt == nil && !storySwitching
    }
    // External playlists belong to the route, never to the editable VideoUpNext.
    var externalDrawerSession:UUID? {
        guard !playlist.isEmpty,!portraitPager,!audioOnly,!offline,!live,!usingProjection,
              !dlna.active,!dlna.busy,!inPictureInPicture,!requestingPicture,!storySwitching,
              story == nil,storyPrompt == nil,let source,source.kind == .video,
              source.episode == 0,source.interactive != true,let library,!library.privacy.locked,
              !library.showLogin,historyScope == library.historyScope,owner == library.account?.id,
              library.activeVideo === self else { return nil }
        return iteration
    }
    var externalDrawerTitle:String {
        if let order = nearbyVideoOrder {
            switch order.origin {
            case .watchLater:return "接力 · 稍后再看"
            case .space:return "接力 · UP 主空间"
            case .favorite:return "接力 · 收藏夹"
            case .none,.unknown:return "接力播放列表"
            }
        }
        return watchLater ? "稍后再看" : "播放列表"
    }
    func selectExternal(_ video:Media,at index:Int,session:UUID) -> Bool {
        guard session == externalDrawerSession,let source,let library,ready,!busy,!controlsLocked,
              !interruption.active,error == nil,
              ExternalQueueSelection.accepts(video,at:index,in:playlist,current:source) else { return false }
        start(video,library:library,jump:0,part:video.cid > 0 ? video.cid : nil,continuing:true)
        return true
    }
    private struct WarmContinuation {
        let key:NextContinuation.Key
        let revision:Int
        let created:TimeInterval
        let detail:VideoMetadata
        let part:String
        let streams:Streams
        let video,audio:AVURLAsset?
        var bufferedPicture:AVPlayerItem? = nil
        var bufferedAudio:AVPlayerItem? = nil
    }
    // The portrait stream window is independent of the normal next-episode
    // timer. It survives a page commit, never a change of owner or network.
    @MainActor private final class PortraitJob {
        let key:NextContinuation.Key
        let started = ProcessInfo.processInfo.systemUptime
        let wifi:Bool
        var task:Task<Void,Never>?
        var prepared:WarmContinuation?
        var standby:PortraitWarmPlayer?
        var loadingHeaders = false
        var failedStandbys = 0
        init(_ key:NextContinuation.Key,wifi:Bool) { self.key = key; self.wifi = wifi }
        func suspendWork() {
            standby?.stop()
            standby = nil
            task?.cancel()
            task = nil
            loadingHeaders = false
        }
        func cancel() {
            suspendWork()
            prepared = nil
        }
    }
    @ObservationIgnored private var portraitWindow:[String:PortraitJob] = [:]
    @ObservationIgnored private var portraitProbe:NWPathMonitor?
    @ObservationIgnored private var portraitWindowRows:[Media] = []
    @ObservationIgnored private var portraitWindowPosition:PortraitPreloadPolicy.Position?
    @ObservationIgnored private var portraitCommitted:Int?
    @ObservationIgnored private var portraitContinuesRate = false
    @ObservationIgnored private var portraitExpiry:Task<Void,Never>?
    @ObservationIgnored private var standbyID:String?
    private func clearPortraitJobs() {
        portraitExpiry?.cancel()
        portraitExpiry = nil
        for job in portraitWindow.values { job.cancel() }
        portraitWindow.removeAll()
        standbyID = nil
    }
    func stopPortraitWindow() {
        clearPortraitJobs()
        portraitProbe?.cancel()
        portraitProbe = nil
        portraitWindowRows.removeAll()
        portraitWindowPosition = nil
        portraitCommitted = nil
        portraitContinuesRate = false
    }
    private var mayWarmPortrait:Bool {
        guard portraitPager,let library,library.activeVideo === self,let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              library.ready,!library.privacy.locked,!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode"),!offline,!live,!audioOnly,
              !inPictureInPicture,!requestingPicture,!player.isExternalPlaybackActive,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              UIApplication.shared.applicationState == .active,error == nil else { return false }
        return true
    }
    private func portraitNetwork() -> Bool? {
        guard let path = portraitProbe?.currentPath,path.status == .satisfied,!path.isConstrained else { return nil }
        if Self.canPreheat(path) { return true }
        if path.usesInterfaceType(.cellular),UserDefaults.standard.bool(forKey:"portraitMobileMetadata") { return false }
        return nil
    }
    func warmPortrait(rows:[Media],position:PortraitPreloadPolicy.Position,committed:Int,continuing:Bool) {
        guard mayWarmPortrait,rows.indices.contains(position.anchor),rows.indices.contains(committed) else {
            stopPortraitWindow()
            return
        }
        portraitWindowRows = rows
        portraitWindowPosition = position
        portraitCommitted = committed
        portraitContinuesRate = continuing
        if portraitProbe == nil {
            let probe = NWPathMonitor()
            portraitProbe = probe
            probe.pathUpdateHandler = { [weak self,weak probe] _ in
                Task { @MainActor in
                    guard let self,let probe,self.portraitProbe === probe else { return }
                    self.clearPortraitJobs()
                    self.reconcilePortrait()
                }
            }
            probe.start(queue:DispatchQueue(label:"BiliPai.portrait.network",qos:.utility))
        } else { reconcilePortrait() }
    }
    private func portraitCriteria(_ target:String,source:String,scope:HistoryScope) -> NextContinuation.Key {
        let prefs = UserDefaults.standard
        let mode = PlaybackQualityMode.read(prefs,portrait:true,cellular:portraitNetwork() == false)
        let speed = PortraitPreloadPolicy.speed(continuing:portraitContinuesRate,current:rate,
            beforeHold:heldRate.previous,preferred:RateChoices.preferred(prefs))
        return .init(scope:scope,source:source,target:target,quality:mode.key,
                     preference:.playback(prefs),speed:speed,saving:mode.saving)
    }
    private func reconcilePortrait() {
        guard mayWarmPortrait,let scope = historyScope,let source,let position = portraitWindowPosition,
              let committed = portraitCommitted,let wifi = portraitNetwork() else { clearPortraitJobs(); return }
        let enabled = !wifi || UserDefaults.standard.bool(forKey:"prefetchVideo")
        let plan = PortraitPreloadPolicy.plan(rows:portraitWindowRows,committed:committed,
                                              position:position,wifi:wifi,enabled:enabled)
        let wanted = plan.items.filter { candidate in
                candidate.key != source.key && CacheJob.validBV(candidate.bv) &&
                !(candidate.bv == source.bv && candidate.cid == 0) &&
                library?.stored.contains(where:{ $0.id == candidate.key }) != true
            }
        let expired = ProcessInfo.processInfo.systemUptime - 45
        let keys = Set(wanted.map(\.key))
        for (name,job) in Array(portraitWindow) {
            if !keys.contains(name) || job.wifi != wifi || job.started < expired ||
                job.key != portraitCriteria(name,source:job.key.source,scope:scope) {
                portraitWindow.removeValue(forKey:name)?.cancel()
            }
        }
        // Foreground buffering always wins. Preserve already parsed metadata
        // and completed headers in the window, without holding a silent player.
        guard ready,!busy,!buffering else {
            standbyID = nil
            for (name,job) in Array(portraitWindow) {
                if job.prepared == nil { portraitWindow.removeValue(forKey:name)?.cancel() }
                else { job.suspendWork() }
            }
            return
        }
        let changes = PortraitPreloadPolicy.delta(active:Set(portraitWindow.keys),targets:wanted)
        let first = plan.standby.flatMap { keys.contains($0) ? $0 : nil }
        if first != standbyID {
            if let prior = standbyID,let job = portraitWindow[prior] {
                job.standby?.stop()
                job.standby = nil
            }
            standbyID = first
        }
        for item in changes.start {
            let key = portraitCriteria(item.key,source:source.key,scope:scope)
            let job = PortraitJob(key,wifi:wifi)
            portraitWindow[item.key] = job
            job.task = Task(priority:.utility) { @MainActor [weak self,weak job] in
                do {
                    let result = try await Service.shared.warmContinuation(item,key:key,portrait:true,cellular:!wifi)
                    guard let self,let job,self.currentPortraitJob(job) else { return }
                    let streams = result.streams
                    // Keep metadata usable even if headers have not arrived.
                    job.prepared = WarmContinuation(key:key,revision:result.revision,created:job.started,
                        detail:result.detail,part:result.part,streams:streams,video:nil,audio:nil)
                    self.warmPortraitHeaders(job)
                } catch {
                    // A later change of window may retry. Never spin on a
                    // failing URL or surface a background error as playback.
                    guard let self,let job,self.portraitWindow[key.target] === job else { return }
                    self.portraitWindow.removeValue(forKey:key.target)?.cancel()
                }
            }
        }
        if let first,let job = portraitWindow[first] {
            if job.prepared?.video == nil { warmPortraitHeaders(job) }
            else { prerollPortrait(job) }
        }
        // Expiration only evicts. A stationary paused page never starts a
        // repeating network fetch to keep signed addresses alive.
        portraitExpiry?.cancel()
        if let oldest = portraitWindow.values.map(\.started).min() {
            portraitExpiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.seconds(max(0.1,oldest+45-ProcessInfo.processInfo.systemUptime))) }
                catch { return }
                self?.expirePortrait()
            }
        }
    }
    private func expirePortrait() {
        let threshold = ProcessInfo.processInfo.systemUptime - 45
        for (name,job) in Array(portraitWindow) where job.started <= threshold {
            portraitWindow.removeValue(forKey:name)?.cancel()
        }
        if let next = portraitWindow.values.map(\.started).min() {
            portraitExpiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.seconds(max(0.1,next+45-ProcessInfo.processInfo.systemUptime))) }
                catch { return }
                self?.expirePortrait()
            }
        }
    }
    private func currentPortraitJob(_ job:PortraitJob) -> Bool {
        !Task.isCancelled && portraitWindow[job.key.target] === job && mayWarmPortrait &&
            portraitNetwork() == job.wifi && historyScope == job.key.scope &&
            ProcessInfo.processInfo.systemUptime - job.started < 45 &&
            job.key == portraitCriteria(job.key.target,source:job.key.source,scope:job.key.scope)
    }
    private func warmPortraitHeaders(_ job:PortraitJob) {
        guard currentPortraitJob(job),job.wifi,ready,!busy,!buffering,!job.loadingHeaders,
              job.failedStandbys < 2,let value = job.prepared,value.video == nil else { return }
        let key = job.key
        guard let track = Self.startupVideo(value.streams,key:key.quality,saving:key.saving) else { return }
        let sound = value.streams.selection(key.audio,rate:key.speed).sound
        job.loadingHeaders = true
        job.task = Task(priority:.utility) { @MainActor [weak self,weak job] in
            guard let self,let job,self.currentPortraitJob(job) else { return }
            async let video = Self.warmAsset(track.url,scope:key.scope,voice:false)
            async let audio = Self.warmAsset(sound?.track.url,scope:key.scope,voice:true)
            let pair = await (video,audio)
            // suspendWork may already have started a new load on the same job.
            guard !Task.isCancelled else { return }
            job.loadingHeaders = false
            guard self.currentPortraitJob(job) else { return }
            guard let picture = pair.0,sound == nil || pair.1 != nil else {
                job.failedStandbys += 1
                return
            }
            job.prepared = WarmContinuation(key:key,revision:value.revision,created:job.started,
                detail:value.detail,part:value.part,streams:value.streams,video:picture,audio:pair.1)
            self.prerollPortrait(job)
        }
    }
    private func prerollPortrait(_ job:PortraitJob) {
        guard currentPortraitJob(job),job.wifi,standbyID == job.key.target,job.standby == nil,
              job.failedStandbys < 2,
              !buffering,!busy,ready,let value = job.prepared,let video = value.video else { return }
        let holder = PortraitWarmPlayer(video:video,audio:value.audio)
        job.standby = holder
        job.task = Task { @MainActor [weak self,weak job,weak holder] in
            guard let holder,job?.standby === holder else { return }
            await holder.prepare()
            guard let job,job.standby === holder else { holder.stop(); return }
            guard let self,self.currentPortraitJob(job),self.standbyID == job.key.target,
                  self.ready,!self.busy,!self.buffering else {
                holder.stop()
                job.standby = nil
                return
            }
            // A failed player must not block the slot. Permit one later
            // reevaluation of this same item, without a request loop.
            if !holder.available {
                holder.stop()
                job.standby = nil
                job.failedStandbys += 1
            }
        }
    }
    private func claimPortrait(_ input:Media,part:Int?) -> WarmContinuation? {
        guard mayWarmPortrait,let scope = historyScope else { return nil }
        var item = input
        if let part { item.cid = part }
        guard let job = portraitWindow.removeValue(forKey:item.key) else { return nil }
        defer { job.cancel() }
        guard job.wifi == portraitNetwork(),job.key == portraitCriteria(item.key,source:job.key.source,scope:scope),
              ProcessInfo.processInfo.systemUptime-job.started < 45,var value = job.prepared else { return nil }
        if let holder = job.standby {
            let pair = holder.take()
            value.bufferedPicture = pair.0
            value.bufferedAudio = pair.1
        }
        return value
    }
    @ObservationIgnored private var preheatMonitor:NWPathMonitor?
    @ObservationIgnored private var preheatAttempt:NextContinuation.Key?
    @ObservationIgnored private var preheatWork:Task<Void,Never>?
    @ObservationIgnored private var preheatFailures = 0
    @ObservationIgnored private var retryPreheatAt:TimeInterval?
    @ObservationIgnored private weak var warmPicture:AVPlayerItem?
    @ObservationIgnored private weak var warmSound:AVPlayerItem?
    @ObservationIgnored private var preheated:WarmContinuation?

    private func cancelPreheat() {
        preheatWork?.cancel()
        preheatWork = nil
        preheatMonitor?.cancel()
        preheatMonitor = nil
        preheatFailures = 0
        retryPreheatAt = nil
        preheatAttempt = nil
        preheated = nil
    }

    // Resolve mobile-only data saver from the actual path. Do not infer a
    // cellular connection from expensive Wi-Fi or the system's Low Data Mode.
    private nonisolated static func playbackConnection(_ path:NWPath) -> PlaybackQualityMode.Connection {
        .init(wifi:path.usesInterfaceType(.wifi),cellular:path.usesInterfaceType(.cellular),
              constrained:path.isConstrained,expensive:path.isExpensive)
    }
    private func startupNetwork(_ monitor:NWPathMonitor) async -> PlaybackQualityMode.Connection {
        let cached = [portraitProbe,preheatMonitor,weakMonitor].compactMap { $0?.currentPath }
            .first { $0.status == .satisfied }
        let updates = AsyncStream<PlaybackQualityMode.Connection>.makeStream(bufferingPolicy:.bufferingOldest(1))
        let output = updates.continuation
        let queue = DispatchQueue(label:"BiliPai.playback.quality",qos:.userInitiated)
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            output.yield(Self.playbackConnection(path))
            output.finish()
        }
        monitor.start(queue:queue)
        queue.asyncAfter(deadline:.now() + .milliseconds(300)) { output.finish() }
        defer { output.finish() }
        if let cached { return Self.playbackConnection(cached) }
        for await network in updates.stream { return network }
        return .unknown
    }
    private static func startupVideo(_ streams:Streams,key:Int,saving:Bool,
                                     codecs:VideoCodecSession = VideoCodecSession()) -> Streams.Track? {
        let hdr = AVPlayer.eligibleForHDRPlayback
        return PlaybackQualityMode.select(streams,key:key,saving:saving,codecs:codecs,hdr:hdr,
            dolby:hdr && AVPlayer.availableHDRModes.contains(.dolbyVision) && VideoCodec.available.contains(.dolby))
    }
    private nonisolated static func canPreheat(_ path:NWPath) -> Bool {
        NextContinuation.allowsNetwork(connected:path.status == .satisfied,wifi:path.usesInterfaceType(.wifi),
            cellular:path.usesInterfaceType(.cellular),expensive:path.isExpensive,constrained:path.isConstrained)
    }

    private nonisolated static func partStreams(_ item:Media,quality:Int,language:String,
                                                 preference:TrackPreference,discovering:Bool,
                                                 revision:Int,scope:HistoryScope? = nil) async throws -> Streams {
        func read(_ voice:String) async throws -> Streams {
            try Task.checkCancellation()
            if let scope {
                return try await Service.shared.replacementStreams(for:item,quality:quality,language:voice,
                    preference:preference,discovering:discovering,scope:scope,revision:revision)
            }
            guard await Service.shared.playbackRevision == revision else { throw CancellationError() }
            return try await Service.shared.streams(for:item,quality:quality,language:voice,
                preference:preference,discovering:discovering)
        }
        do {
            return try await read(language)
        } catch is AdaptiveVideoPolicy.MissingVoice where !language.isEmpty {
            // Only the local missing-language result permits one fallback.
            // Access, login, region and network failures still propagate.
            return try await read("")
        }
    }
    private func partQuality(_ target:Media,cid:Int?,library:Library) -> AdaptiveVideoPolicy.Part? {
        guard let source,let cid,historyScope == library.historyScope,owner == library.account?.id,
              !library.privacy.locked,!offline,!audioOnly,!live,!portraitPager,!usingProjection,
              !dlna.active,!dlna.busy,!compatible,!checkingMP4,!storySwitching,error == nil,
              streams?.isDash == true,let currentVideo,ready || qualitySwitch.pending != nil else { return nil }
        var priorVoice:(quality:Int,language:String)?
        if let prior = voiceReturn,prior.scope == historyScope,prior.item == source.key,
           prior.menu.visit == iteration,prior.menu.pair == failurePair,prior.menu.response == streams?.response {
            priorVoice = (prior.video.id,prior.previous.language)
        }
        return AdaptiveVideoPolicy.part(from:source,to:target,cid:cid,known:parts.contains { $0.id == cid },
            current:currentVideo.id,pendingPrevious:qualitySwitch.pending?.previous.id,
            mode:effectiveVideoMode,language:language,pendingVoice:priorVoice)
    }
    private func preheatIntent() -> (key:NextContinuation.Key,target:Media)? {
        let prefs = UserDefaults.standard
        guard partSelection == nil,prefs.bool(forKey:"prefetchVideo"),let source,let library,let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              library.activeVideo === self,!library.privacy.locked,!offline,!live,!usingProjection,!compatible,
              !storySwitching,story == nil,!afterCurrent,countdown == nil,!interacting,!abLoop.isActive,
              language.isEmpty,displacedIntent == nil,!interruption.active,error == nil,
              UIApplication.shared.applicationState == .active,
              NextContinuation.allowed(enabled:prefs.bool(forKey:"prefetchVideo"),privateMode:prefs.bool(forKey:"privateMode"),
                  lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled,audioOnly:audioOnly,portrait:portraitPager,slow:buffering)
        else { return nil }
        let mode = playbackCompletion
        guard mode != .stop,mode != .repeatOne else { return nil }
        // Display sorting must not reverse the publication order used for
        // end-of-video continuation, the preview card and preheating.
        let entries = playlist.isEmpty && !watchLater ? episodeGuide.continuation(source) : playlist
        let index = EpisodeGuide.playbackIndex(of:source,in:entries,external:!playlist.isEmpty)
        let orderedParts = playbackParts
        let action = nearbyStep() ?? mode.next(current:source.cid,parts:watchLater ? [] : orderedParts.map(\.id),index:index,count:entries.count,
            autoParts:prefs.bool(forKey:"continueParts"),
            autoList:CompletionChoice.autoList(external:source.episode == 0 && (!playlist.isEmpty || watchLater),
                parts:prefs.bool(forKey:"continueParts"),list:prefs.bool(forKey:"continueList")))
        let queueEligible = canShowDrawer && entries.isEmpty && (orderedParts.isEmpty || orderedParts.last?.id == source.cid)
        let queued = queueEligible && upcoming.queued(after:source,mode:mode) != nil ? nextSuggestion : nil
        let plan = NextContinuation.planned(action,queued:queued)
        guard let target = NextContinuation.target(source:source,action:plan,entries:entries,queued:queued),
              !library.stored.contains(where:{ $0.id == target.key }) else { return nil }
        // Ordinary continuation preheating is already Wi-Fi only.
        let qualityMode = partQuality(target,cid:target.cid,library:library)?.effectiveRequest(
            saving:PlaybackQualityMode.saver(prefs).active(cellular:false)) ??
            PlaybackQualityMode.read(prefs,portrait:false,cellular:false)
        let key = NextContinuation.Key(scope:scope,source:source.key,target:target.key,
            quality:qualityMode.key,preference:.playback(prefs),speed:rate,saving:qualityMode.saving,
            continuingPart:qualityMode.continuingPart)
        return (key,target)
    }

    // Let AVFoundation read the container header on the actual asset to be
    // handed off. A standalone Range request would not prime AVPlayer's cache.
    private nonisolated static func warmAsset(_ url:URL?,scope:HistoryScope,voice:Bool) async -> AVURLAsset? {
        guard let url,url.scheme == "https",!Task.isCancelled else { return nil }
        let options:[String:Any] = [AVURLAssetHTTPUserAgentKey:Service.ua,
            "AVURLAssetHTTPHeaderFieldsKey":["Referer":Service.site],
            AVURLAssetAllowsCellularAccessKey:false,AVURLAssetAllowsExpensiveNetworkAccessKey:false,
            AVURLAssetAllowsConstrainedNetworkAccessKey:false]
        let asset = PlaybackMediaTransfer.shared.asset(url,account:scope.session,voice:voice,wifiOnly:true)
            ?? AVURLAsset(url:url,options:options)
        let playable = await withTaskCancellationHandler {
            (try? await asset.load(.isPlayable)) == true
        } onCancel: { asset.cancelLoading() }
        return playable && !Task.isCancelled ? asset : nil
    }

    private func preheatStillCurrent(_ key:NextContinuation.Key,token:UUID) -> Bool {
        guard !Task.isCancelled,iteration == token,ready,player.timeControlStatus == .playing,
              pendingSeek == nil,preheatAttempt == key,let monitor = preheatMonitor,
              Self.canPreheat(monitor.currentPath) else { return false }
        return preheatIntent()?.key == key
    }

    // The transport already samples the playback clock. No second polling
    // loop, new timer, or network monitor during the main body of a video.
    private func updatePreheat() {
        guard duration >= 10,clock >= 0,duration-clock <= 25 else {
            if preheatMonitor != nil { cancelPreheat() }
            return
        }
        guard let intent = preheatIntent() else {
            if preheatMonitor != nil { cancelPreheat() }
            return
        }
        let key = intent.key
        if let previous = preheatAttempt,previous != key { cancelPreheat() }
        if let saved = preheated {
            if ProcessInfo.processInfo.systemUptime - saved.created >= 45 { cancelPreheat() }
            return
        }
        guard ready,pendingSeek == nil,player.timeControlStatus == .playing,
              NextContinuation.delay(duration:duration,position:clock,speed:rate) == 0,
              bufferedTo-clock >= min(3,duration-clock-0.1) else {
            if preheatMonitor != nil { cancelPreheat() }
            return
        }
        guard let monitor = preheatMonitor else {
            let probe = NWPathMonitor()
            preheatMonitor = probe
            probe.pathUpdateHandler = { [weak self,weak probe] path in
                guard !Self.canPreheat(path) else { return }
                Task { @MainActor in
                    guard let self,let probe,self.preheatMonitor === probe else { return }
                    self.preheatWork?.cancel()
                    self.preheatWork = nil
                    self.preheated = nil
                    self.preheatFailures = 0
                    self.retryPreheatAt = nil
                    self.preheatAttempt = nil
                }
            }
            probe.start(queue:DispatchQueue.global(qos:.utility))
            return
        }
        if let retryPreheatAt,ProcessInfo.processInfo.systemUptime >= retryPreheatAt {
            self.retryPreheatAt = nil
            preheatAttempt = nil
        }
        guard preheatAttempt == nil,Self.canPreheat(monitor.currentPath) else { return }
        let token = iteration
        preheatAttempt = key
        preheatWork = Task(priority:.utility) { [weak self] in
            guard self?.preheatStillCurrent(key,token:token) == true else { return }
            do {
                let start = ProcessInfo.processInfo.systemUptime
                let result = try await Service.shared.warmContinuation(intent.target,key:key)
                guard self?.preheatStillCurrent(key,token:token) == true else { return }
                guard let selected = Self.startupVideo(result.streams,key:key.quality,saving:key.saving) else { return }
                let sound = result.streams.selection(key.audio,rate:key.speed).sound
                async let video = Self.warmAsset(selected.url,scope:key.scope,voice:false)
                async let audio = Self.warmAsset(sound?.track.url,scope:key.scope,voice:true)
                let pair = await (video,audio)
                guard await Service.shared.playbackRevision == result.revision,
                      self?.preheatStillCurrent(key,token:token) == true else { return }
                // Stream and detail responses are reusable even if neither
                // container header could be probed before the next episode.
                self?.preheated = WarmContinuation(key:key,revision:result.revision,created:start,
                    detail:result.detail,part:result.part,streams:result.streams,video:pair.0,audio:pair.1)
            } catch let error as URLError {
                // No repeated attempts for login, policy or server refusals.
                guard [.timedOut,.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed].contains(error.code),
                      let self,self.preheatStillCurrent(key,token:token) else { return }
                self.preheatFailures += 1
                if let delay = NextContinuation.retryDelay(failures:self.preheatFailures,remaining:self.duration-self.clock) {
                    self.retryPreheatAt = ProcessInfo.processInfo.systemUptime + delay
                }
            } catch { return }
        }
    }
    private func continuationForStart(_ input:Media,part:Int?) -> WarmContinuation? {
        guard let prepared = preheated,let monitor = preheatMonitor,Self.canPreheat(monitor.currentPath),
              let intent = preheatIntent(),intent.key == prepared.key else { return nil }
        var item = input
        if let part { item.cid = part }
        return item.key == prepared.key.target ? prepared : nil
    }

    private(set) var nextWatch = NextWatchPolicy()
    func chooseNearbyShuffle() {
        guard ready,!busy,!live,!usingProjection,!audioOnly,!dlna.active,!dlna.busy,!controlsLocked,
              storyPrompt == nil,nearbyVideoOrder?.shuffled == false else { return }
        nearbyOrder?.shuffle()
        nextWatch = NextWatchPolicy()
        cancelPreheat()
        showFeedback(.message(afterCurrent ? "本次仍按定时设置播完暂停" : "接力列表随机播放","shuffle"))
        updateNowPlaying()
    }
    func chooseCompletion(_ value:CompletionChoice) {
        guard ready,!live,!usingProjection,!audioOnly,!dlna.active,!controlsLocked,
              storyPrompt == nil,nearbyVideoOrder?.shuffled == true || playbackCompletion != value else { return }
        let defaults = UserDefaults.standard
        if nearbyOrder != nil {
            guard nearbyVideoOrder != nil else { return }
            nearbyOrder?.choose(value)
        } else {
            defaults.set(value.rawValue,forKey:CompletionChoice.key)
        }
        nextWatch = NextWatchPolicy()
        cancelPreheat()
        if defaults.object(forKey:OfficialVibration.master) as? Bool != false {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        showFeedback(.message(afterCurrent ? "本次仍按定时设置播完暂停" : value.title,value.symbol))
        updateNowPlaying()
    }
    private func watchTarget(style:Int,source:Media,mode:CompletionChoice) -> NextWatchPolicy.Target? {
        if let step = nearbyStep() {
            switch step {
            case .part(let cid):
                guard let i = parts.firstIndex(where:{ $0.id == cid }) else { return nil }
                let part = parts[i]
                var row = source
                row.cid = cid
                row.title = part.title.trimmed.or("第 \(i+1) P")
                row.cover = part.cover.trimmed.or(source.cover)
                row.duration = part.duration
                row.progress = 0
                row.viewedAt = 0
                return .init(kind:.part(i),item:row)
            case .entry(let i):
                guard playlist.indices.contains(i) else { return nil }
                return .init(kind:.playlist(i),item:playlist[i])
            case .stop,.repeatCurrent:return nil
            }
        }
        let queued = upcoming.queued(after:source,mode:mode)
        if style == 2 {
            // The independent eight-second card only advertises an existing
            // automatic continuation. It cannot turn on related autoplay.
            guard let next = nextSuggestion else { return nil }
            return .init(kind:queued?.key == next.key ? .queue : .related,item:next)
        }
        let external = !playlist.isEmpty || watchLater
        let entries = external ? playlist : episodeGuide.continuation(source)
        // Detail already applies tag and sponsor filters. Re-check the
        // lightweight user exclusions on tap, even before the next UI pass.
        let defaults = UserDefaults.standard
        let related = HomeNotInterested.filter(recommendations,
            bvids:HomeNotInterested.values(defaults.string(forKey:"homeHiddenBvids") ?? ""),
            mids:HomeNotInterested.mids(defaults.string(forKey:"homeHiddenMids") ?? ""),
            keywords:HomeNotInterested.values(defaults.string(forKey:"homeHiddenKeywords") ?? ""))
        return NextWatchPolicy.hint(source:source,mode:mode,parts:parts,entries:entries,external:external,
                                    queued:queued,related:related,reverseParts:reversedParts)
    }
    func watchSample(style:Int,allowed:Bool) -> NextWatchPolicy.Sample {
        let visit = NextWatchPolicy.Visit(token:iteration,key:source?.key ?? "",style:style)
        let seconds = VideoUpNext.seconds(position:clock,duration:duration,style:style)
        guard seconds != nil,allowed,ready,playing,!busy,!buffering,firstFrame,error == nil,
              !audioOnly,!live,!portraitPager,!offline,!inPictureInPicture,!requestingPicture,
              !controlsLocked,!usingProjection,!player.isExternalPlaybackActive,!dlna.active,!dlna.busy,
              player.timeControlStatus == .playing,player.rate > 0,pendingSeek == nil,
              !interruption.active,displacedIntent == nil,!storySwitching,story == nil,storyPrompt == nil,
              !afterCurrent,countdown == nil,!interacting,!abLoop.isActive,
              let source,source.interactive != true,source.episode == 0,let library,
              library.activeVideo === self,!library.privacy.locked,let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              UIApplication.shared.applicationState == .active else {
            return .init(visit:visit,seconds:seconds,eligible:false,offer:nil)
        }
        let mode = playbackCompletion
        let target = watchTarget(style:style,source:source,mode:mode)
        return .init(visit:visit,seconds:seconds,eligible:true,
                     offer:target.map { .init(visit:visit,mode:mode,target:$0) })
    }
    func observeWatch(_ sample:NextWatchPolicy.Sample) {
        guard sample.visit.token == iteration,sample.visit.key == source?.key else { return }
        var state = nextWatch
        state.observe(sample)
        if nextWatch != state { nextWatch = state }
    }
    func closeWatch(_ offer:NextWatchPolicy.Offer) {
        nextWatch.close(offer)
    }
    func playWatch(_ offer:NextWatchPolicy.Offer,allowed:Bool) {
        let style = UserDefaults.standard.object(forKey:"nextVideoPrompt") as? Int ?? 2
        let sample = watchSample(style:style,allowed:allowed)
        let fresh = nextWatch.visible(sample) == offer
        nextWatch.close(offer)
        guard fresh,let source,let library,
              VideoUpNext.seconds(position:player.currentTime().seconds,duration:duration,style:style) != nil
        else { return }
        let row = offer.target.item
        switch offer.target.kind {
        case .part:
            start(original ?? source,library:library,jump:0,part:row.cid,continuing:true,forcedPlay:true,
                  online:onlineRequested,selectedEpisode:true)
        case .collection,.playlist:
            start(row,library:library,jump:0,part:row.cid > 0 ? row.cid : nil,continuing:true,forcedPlay:true)
        case .queue,.related:
            playFromDrawer(row)
        }
    }

    var nextSuggestion:Media? {
        guard canShowDrawer,let source,!afterCurrent,!interacting,!abLoop.isActive else { return nil }
        let prefs = UserDefaults.standard
        let mode = playbackCompletion
        let lastPart = parts.isEmpty || (reversedParts ? parts.first?.id : parts.last?.id) == source.cid
        return upcoming.next(current:source,related:recommendations,mode:mode,
            allowRelated:prefs.bool(forKey:"continueRelated"),hasNextPart:!lastPart,
            inCollection:!episodeGuide.continuation(source).isEmpty)
    }
    func playFromDrawer(_ video:Media,previous:Bool = false) {
        guard let library,let source,canShowDrawer,!controlsLocked,!inPictureInPicture,
              VideoUpNext.valid(video,current:source),
              upcoming.lineup.contains(video) || recommendations.contains(video) else { return }
        let back = previous && upcoming.previous?.key == video.key
        start(video,library:library,jump:0,part:video.cid > 0 ? video.cid : nil,continuing:true,forcedPlay:true)
        if back { previousQueueKey = video.key }
    }
    func editDrawer(_ revision:UUID,_ change:(inout VideoUpNext)->Void) {
        guard canShowDrawer,let library,let scope = historyScope else { return }
        library.editVideoQueue(scope:scope,revision:revision,change)
    }
    func appendRecommendations(_ rows:[Media],revision:UUID) {
        guard canShowDrawer,let source,source.cid > 0,rows == recommendations.filter({ VideoUpNext.valid($0,current:source) }) else { return }
        editDrawer(revision) { queue in
            queue.appendPage(rows,current:source,revision:revision)
        }
    }
    func putInDrawer(_ item:Media,first:Bool,revision:UUID) {
        guard let source,canShowDrawer,source.cid > 0,
              recommendations.contains(item) || upcoming.items.contains(item) ||
              episodeGuide.groups.contains(where:{ group in group.rows.contains { $0.item.key == item.key } }) else { return }
        editDrawer(revision) { queue in
            queue.put(item,first:first,current:source)
        }
    }
    #if DEBUG && targetEnvironment(simulator)
    func inspectQueue(_ library:Library) {
        guard ProcessInfo.processInfo.arguments.contains("--queue-check"),library.account == nil else { return }
        self.library = library
        owner = nil
        historyScope = library.historyScope
        source = library.videoQueue.current
    }
    #endif
    private func confirmDrawerSelection() {
        guard !awaitingPartOutput,canShowDrawer,let source,let revision = queueRevision else { return }
        let previous = previousQueueKey == (obsoleteQueuePart?.key ?? source.key)
        editDrawer(revision) { queue in
            queue.confirm(source,goingBack:previous,partOrigin:queuePartOrigin,obsolete:obsoleteQueuePart)
        }
        obsoleteQueuePart = nil
        queuePartOrigin = nil
        previousQueueKey = nil
        queueRevision = nil
    }
    var watchLater = false
    var interacting = false
    // The standalone vertical pager owns its queue. Never dispatch a page
    // completion to the detail player's playlist or related-video drawer.
    @ObservationIgnored var portraitPager = false
    private(set) var portraitLoan:PortraitMainPlayerSyncPolicy.Loan?
    private(set) var awaitingPortraitOutput = false

    private func shareablePortraitSession(_ visit:PortraitMainPlayerSyncPolicy.Visit,
                                          loan:PortraitMainPlayerSyncPolicy.Loan) -> Bool {
        guard let library,library.ready,library.activeVideo === self,library.mini == nil,
              library.pictureOwner == nil,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id,
              loan.owns(visit,scope:library.historyScope,user:owner,seat:visit.seat),
              loan.matches(visit.snapshot,source:source),original != nil,seat.floating == nil,
              detailConfirmed,ready,firstFrame,!busy,error == nil,!live,!offline,!audioOnly,
              !storySwitching,storyPrompt == nil,!controlsLocked,!changingLanguage,
              !awaitingSound,!interruption.active,displacedIntent == nil,
              !inPictureInPicture,!requestingPicture,!inFullScreen,!usingProjection,
              !player.isExternalPlaybackActive,!dlna.active,!dlna.busy,
              !checkingMP4,choosingCDN == nil,canReplaceCDN,quality != 125,quality != 126,
              visit.matchesQueue(playlist,watchLater:watchLater),visit.linkedVideo == nil,
              countdown == nil,!afterCurrent else { return false }
        return true
    }
    private func movePortraitOutput() {
        portraitPause = nil
        portraitCommandVisit = nil
        portraitCommandRoute = nil
        // Only relinquish the old AVKit output. Retain the AVPlayerItem,
        // auxiliary audio player, time observers and Now Playing session.
        if let display,display.player === player { display.player = nil }
        display = nil
        surfaceWatch = SurfaceWatch()
        awaitingPortraitOutput = true
        releaseSpeed(force:true)
        releaseBulletScrub()
        dragPreview = nil
        selectedBullet = nil
        portraitClean = false
        portraitEnd = nil
        interacting = false
        invalidateFoldPause()
        updateNowPlaying()
    }
    func lendToPortrait(_ visit:PortraitMainPlayerSyncPolicy.Visit) -> Bool {
        let loan = PortraitMainPlayerSyncPolicy.Loan(visit)
        guard !portraitPager,portraitLoan == nil,!visit.finished,!visit.shared,
              shareablePortraitSession(visit,loan:loan),canMovePortraitOutput(for:visit.snapshot.item.key),
              seat.leave(visit.seat,to:nil) else { return false }
        cancelPreheat()
        visit.markShared()
        portraitLoan = loan
        portraitPager = true
        movePortraitOutput()
        return true
    }
    func reclaimPortrait(_ visit:PortraitMainPlayerSyncPolicy.Visit,seat token:UUID) -> Bool {
        guard visit.shared,visit.dismissed,let loan = portraitLoan,loan.id == visit.id,
              token == loan.seat,seat.detail == nil,portraitPager,visit.author == nil,
              shareablePortraitSession(visit,loan:loan),visit.snapshot.play == relatedPlaybackIntent else { return false }
        portraitLoan = nil
        stopPortraitWindow()
        portraitPager = false
        seat.enter(token)
        movePortraitOutput()
        // A new page may already have rendered in the pager. Its queue
        // revision is still pending because the pager owns its own sequence.
        confirmDrawerSelection()
        return true
    }
    func discardPortrait(_ visit:PortraitMainPlayerSyncPolicy.Visit) {
        guard portraitLoan?.id == visit.id else { return }
        portraitLoan = nil
        portraitPager = false
        stopPortraitWindow()
        guard seat.detail == nil,seat.floating == nil,!inPictureInPicture,!requestingPicture,
              library?.pictureOwner?.delegate.engine !== self else { return }
        stop()
    }
    var portraitTap:UInt = 0
    var portraitClean = false
    var ownsVideoEnhancement:Bool {
        guard seat.ownsDetail || portraitPager,let library,library.activeVideo === self,
              historyScope == library.historyScope,owner == library.account?.id,
              !library.privacy.locked,!live,!audioOnly else { return false }
        return true
    }
    private(set) var portraitEnd:UUID?
    // SwiftUI may defer a rendered frame until foreground. Publish directly
    // to the owning pager from the main-actor item completion as well.
    let portraitDidEnd = PassthroughSubject<UUID,Never>()
    @ObservationIgnored private var portraitEndIntent = false
    @ObservationIgnored private var portraitResumeOnInstall = false
    @ObservationIgnored private var portraitPause:PortraitMainPlayerSyncPolicy.Inactivity? {
        didSet { if portraitPause == nil { portraitResumeOnInstall = false } }
    }
    private var portraitPauseOwner:PortraitMainPlayerSyncPolicy.Inactivity? {
        guard portraitPager,!live,!audioOnly,let library,library.activeVideo === self,
              library.ready,!library.privacy.locked,!library.showLogin,library.sleepFinished == nil,
              library.pictureOwner == nil,library.mini == nil,owner == library.account?.id,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              let source,source.kind == .video,source.episode == 0,!source.bv.trimmed.isEmpty,
              source.interactive != true,source.episodeRestriction == nil,ready || busy,
              !storySwitching,storyPrompt == nil,error == nil,!sleepDeadlinePassed,
              !interruption.active,audioHandoff == nil,!bluetoothResume.pending,displacedIntent == nil,
              !inPictureInPicture,!requestingPicture,!usingProjection,!player.isExternalPlaybackActive,
              !dlna.active,!dlna.busy,player.status != .failed,player.currentItem?.status != .failed,
              sound.currentItem?.status != .failed,!queuedAudioPause else { return nil }
        let output = Self.policyForOutput(AVAudioSession.sharedInstance())
        guard output.headphone || output.output == .speaker else { return nil }
        let window = display?.viewIfLoaded?.window?.windowScene?.session.persistentIdentifier
        return .init(scope:scope,playback:iteration,loan:portraitLoan?.id,bv:source.bv,
                     aid:source.aid,cid:source.cid,pair:ready ? failurePair : nil,output:output,
                     window:window,deadline:countdown,afterCurrent:afterCurrent)
    }
    func portraitDeparture(in library:Library) -> PortraitMainPlayerSyncPolicy.Departure {
        let safe = portraitPager && library.activeVideo === self && !library.privacy.locked &&
            historyScope == library.historyScope && owner == library.account?.id &&
            !queuedAudioPause && !interruption.active && audioHandoff == nil && !bluetoothResume.pending &&
            !sleepDeadlinePassed && displacedIntent == nil && !player.isExternalPlaybackActive &&
            !usingProjection && !dlna.busy && !dlna.active
        return .init(scope:library.historyScope,listener:library.listener.audioBarID,
                     output:safe ? Self.policyForOutput(AVAudioSession.sharedInstance()) : nil)
    }
    func portraitArrival(_ departure:PortraitMainPlayerSyncPolicy.Departure?,
                         in library:Library,play:Bool) -> PortraitMainPlayerSyncPolicy.Departure.Action {
        let listener = library.listener
        let audio = listener.audioBarID != nil && (listener.playing || listener.requestedPlay ||
            listener.buffering || listener.audioHandoff != nil || listener.bluetoothResume.pending ||
            listener.player.rate != 0 || listener.sound.rate != 0)
        let busyElsewhere = library.activeVideo.map { $0 !== self } == true ||
            library.mini != nil || library.pictureOwner != nil ||
            library.resumedVideo.map { $0.session.engine !== self } == true
        let session = AVAudioSession.sharedInstance()
        let wantsPlay = play && departure != nil && library.sleepFinished == nil &&
            !library.privacy.locked && !library.showLogin && !session.isOtherAudioPlaying
        let gate = departure ?? .init(scope:library.historyScope,listener:nil,output:nil)
        return gate.action(scope:library.historyScope,listener:listener.audioBarID,audioActive:audio,
                           occupied:busyElsewhere,output:Self.policyForOutput(session),play:wantsPlay)
    }
    var portraitSuspendedIntent:Bool {
        guard let previous = portraitPause else { return false }
        return previous.permits(portraitPauseOwner,now:.now)
    }
    @discardableResult func suspendPortraitPlayback() -> Bool {
        guard portraitPager else { return false }
        portraitResumeOnInstall = false
        if portraitPause != nil,!requestedPlay,!playing,player.rate == 0,sound.rate == 0 {
            if !portraitSuspendedIntent { portraitPause = nil }
            return portraitPause != nil
        }
        let prior = relatedPlaybackIntent ? portraitPauseOwner : nil
        pause()
        guard let prior,prior.permits(portraitPauseOwner,now:.now),
              !requestedPlay,player.rate == 0,sound.rate == 0 else { return false }
        portraitPause = prior
        return true
    }
    func restorePortraitPlayback(allowed:Bool) {
        let stored = portraitPause
        portraitPause = nil
        guard allowed,let stored,stored.permits(portraitPauseOwner,now:.now),
              UIApplication.shared.applicationState == .active,!expireSleepTimer(),
              !AVAudioSession.sharedInstance().isOtherAudioPlaying,
              !requestedPlay,!playing,!buffering,player.rate == 0,sound.rate == 0 else { return }
        if let scene = display?.viewIfLoaded?.window?.windowScene,scene.activationState != .foregroundActive { return }
        if !ready,busy {
            // The scene returned before metadata. Carry the original
            // output identity to install instead of enabling autoplay.
            portraitPause = stored
            portraitResumeOnInstall = true
            return
        }
        if ready,duration.isFinite,duration > 0,portraitTransferTime >= duration { return }
        // An automatic foreground transition never seeks to zero at the end.
        startPlaying(restartAtEnd:false,portraitResume:stored)
    }
    func flushPortraitHistory() {
        guard portraitPager,ownsVideoEnhancement,ready,error == nil else { return }
        samplePosition()
        updateHeartbeat(flush:true)
        save()
    }
    func canAdvancePortraitInBackground() -> Bool {
        canAdvancePortraitAfterEnd(background:true)
    }
    func canAdvancePortraitAfterEnd(background:Bool) -> Bool {
        guard portraitPager,portraitEndIntent,ownsVideoEnhancement,ready,!busy,error == nil,
              !interruption.active,!bluetoothResume.pending,displacedIntent == nil,
              !interacting,pendingSeek == nil,!requestedPlay,!playing,!queuedAudioPause,
              !inPictureInPicture,!requestingPicture,!usingProjection,
              !dlna.busy,!dlna.active,!player.isExternalPlaybackActive,
              !storySwitching,storyPrompt == nil,library?.sleepFinished == nil,
              !background || sessionExit(.read()).background else { return false }
        return !expireSleepTimer()
    }
    func permitsPortraitBackgroundTarget(_ row:Media) -> Bool {
        guard let target = PlayerBackgroundChoices.Target(row,scope:historyScope) else { return false }
        // A per-video opt-in covers other parts of the same BV only. Respect
        // any explicit opt-out from an earlier visit to the next item too.
        return backgroundChoices.selection(for:target) ?? PlaybackExitBehavior.read().background
    }
    func replayPortrait() {
        guard portraitPager,ready,!interruption.active,error == nil else { return }
        replayCurrentItem()
    }
    @ObservationIgnored private var continuing = false
    private(set) var loadIssue:PlaybackLoadIssue?
    private(set) var loadHold:PlaybackCooldown.Hold?
    var error: String? {
        didSet {
            loadIssue = nil
            loadHold = nil
            if error != nil { controlsLocked = false }
        }
    }
    private var ordinaryLoad:Bool {
        !offline && !audioOnly && source?.kind == .video && source?.episode == 0
    }
    var canRetryPlayback:Bool {
        guard error != nil,!busy,!checkingMP4,let library,let scope = historyScope,
              !library.privacy.locked,!library.showLogin,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id else { return false }
        return offline ? offlineRetry : loadIssue?.retryable != false
    }
    var retryLabel:String {
        if let interrupted = partRecoveryChoices { return "重试 " + interrupted.previousTitle }
        if let loadHold,loadHold.remaining(ProcessInfo.processInfo.systemUptime) > 0 {
            return loadHold.global ? "清除本机等待并重试" : "立即重试"
        }
        switch loadIssue {
        case .challenge:return "验证后重试"
        case .missingCID:return "重新加载"
        default:return "重试播放"
        }
    }
    var notice: String?
    private(set) var feedback:PlayerFeedback?
    @ObservationIgnored private var hideFeedback:Task<Void,Never>?
    func showFeedback(_ value:PlayerFeedback?,seconds:Double? = 1.1) {
        if value?.compactSpeed == true,speedGuide.dismissed { return }
        if let value,!value.visible(hidden:UserDefaults.standard.bool(forKey:SpeedHint.hiddenKey),picture:inPictureInPicture) {
            // Hidden rate feedback must not suppress loading or cancel an
            // unrelated volume/brightness message on the same surface.
            if feedback?.usesSpeedHint == true { showFeedback(nil) }
            return
        }
        hideFeedback?.cancel()
        hideFeedback = nil
        feedback = value
        guard value != nil,let seconds else { return }
        hideFeedback = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.feedback = nil
        }
    }
    private struct ScreenMove {
        let id,session,route,pair:UUID
        let item,host:ObjectIdentifier
        let progress:FullscreenProgress
        var settled = false
    }
    @ObservationIgnored private var screenMove:ScreenMove?
    @ObservationIgnored private var screenJump:AnyCancellable?
    private func clearScreenMove() {
        screenMove = nil
        screenJump = nil
    }
    private var canKeepScreenPosition:Bool {
        guard let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              owner == library.account?.id,historyScope == library.historyScope else { return false }
        return !live && !audioOnly && !portraitPager && !inPictureInPicture && !requestingPicture &&
            !dlna.active && !dlna.busy && !usingProjection && !player.isExternalPlaybackActive &&
            !interruption.active && !storySwitching && storyPrompt == nil && displacedIntent == nil &&
            dragPreview == nil && previewOwner == nil && error == nil && choosingCDN == nil &&
            UIApplication.shared.applicationState == .active && seat.floating == nil
    }
    func beginScreenMove(_ controller:AVPlayerViewController?) -> UUID? {
        guard let controller,ownsDisplay(controller) else { return nil }
        clearScreenMove()
        guard canKeepScreenPosition,let main = player.currentItem,controller.player === player,
              let position = FullscreenProgress.anchor(current:main.currentTime().seconds,
                  ticket:pendingSeek,window:onlineSeek),
              let progress = FullscreenProgress(position:position,duration:duration,
                  playing:requestedPlay || player.rate > 0,ready:ready && main.status == .readyToPlay,
                  buffering:pendingSeek != nil || buffering || player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  ended:duration > 0 && clock >= duration,seek:seekRevision,now:ProcessInfo.processInfo.systemUptime)
        else { return nil }
        let id = UUID()
        screenMove = ScreenMove(id:id,session:iteration,route:outputRevision,pair:failurePair,item:ObjectIdentifier(main),
                                host:ObjectIdentifier(controller),progress:progress)
        // AVKit's own scrubber can seek without calling Transport.seek.
        // A time jump on that host supersedes the pre-transition snapshot.
        if controller.showsPlaybackControls {
            screenJump = NotificationCenter.default.publisher(for:AVPlayerItem.timeJumpedNotification,object:main)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        if self?.screenMove?.id == id { self?.clearScreenMove() }
                    }
                }
        }
        return id
    }
    func finishScreenMove(_ id:UUID?,cancelled:Bool = false) {
        guard let id,id == screenMove?.id else { return }
        if cancelled { clearScreenMove() }
        else { screenMove?.settled = true }
    }
    private func restoreScreenMove(_ main:AVPlayerItem) {
        guard let move = screenMove else { return }
        guard canKeepScreenPosition,move.session == iteration,move.route == outputRevision,move.pair == failurePair,
              move.item == ObjectIdentifier(main),let display,move.host == ObjectIdentifier(display),
              display.player === player else { clearScreenMove(); return }
        let position = main.currentTime().seconds
        // Let both tracks finish the original seek and present the new frame.
        // A user seek, pause, route change or item replacement cancels this move.
        let settled = move.settled && pendingSeek == nil && audioSeek == nil && firstFrame
        let decision = move.progress.decide(current:position,settled:settled,
            ready:ready && !busy && main.status == .readyToPlay && player.timeControlStatus == .playing,
            playing:requestedPlay || player.rate > 0,ended:duration > 0 && position >= duration,
            seek:seekRevision,now:ProcessInfo.processInfo.systemUptime)
        guard decision != .wait else { return }
        clearScreenMove()
        if case let .restore(target) = decision { seek(target) }
    }
    var inFullScreen = false {
        didSet {
            if !inFullScreen { controlsLocked = false; screenHost = nil; padShade = 0 }
            applyFrame(force:true)
        }
    }
    @ObservationIgnored weak var fullscreenTools:FullscreenTools?
    private(set) var controlsLocked = false
    private var requestedFlip = VideoFlip()
    @ObservationIgnored private var displayedFlip = VideoFlip()
    var permitsFlip:Bool {
        VideoFlip.available(custom:display?.parent is PlayerViewport && seat.ownsDetail,
            ordinary:source?.kind == .video && source?.episode == 0 && !live && !audioOnly,
            remote:usingProjection || player.isExternalPlaybackActive,
            picture:inPictureInPicture || requestingPicture,quality:quality)
    }
    var videoFlip:VideoFlip { permitsFlip ? requestedFlip : VideoFlip() }
    func flipVideo(horizontal:Bool,for key:String) {
        guard permitsFlip,source?.key == key,ready,!busy,!controlsLocked,!storySwitching,storyPrompt == nil else { return }
        resumeZoomGesture()
        if horizontal { requestedFlip.horizontal.toggle() } else { requestedFlip.vertical.toggle() }
        applyFrame(force:true)
    }
    func restoreVideoFrame(for key:String) {
        guard source?.key == key,!controlsLocked else { return }
        let mirrored = requestedFlip.enabled
        requestedFlip = VideoFlip()
        resetZoom(animated:!mirrored)
    }
    private var frames = FrameSession()
    @ObservationIgnored private weak var screenHost:UIView?
    @ObservationIgnored private var lastGravity:FrameMode.Gravity?
    @ObservationIgnored private var lastScale:CGFloat = 1
    private(set) var zoomScale:Double = 1
    private(set) var zoomPanX:Double = 0
    private(set) var zoomPanY:Double = 0
    @ObservationIgnored private var lastZoomScale:Double = 1
    @ObservationIgnored private var lastZoomPanX:Double = 0
    @ObservationIgnored private var lastZoomPanY:Double = 0
    var frameMode:FrameMode {
        frames.mode(for:source?.id ?? "",default:UserDefaults.standard.integer(forKey:"fullFrame"))
    }
    func mountScreen(_ host:UIView) {
        screenHost = host
        applyFrame(force:true)
    }
    func lockControls(_ value:Bool) {
        guard value else {
            controlsLocked = false
            if inFullScreen { fullscreenTools?.showTools() }
            return
        }
        guard inFullScreen,!inPictureInPicture,ready,!live,!audioOnly,storyPrompt == nil,
              !storySwitching,error == nil else { return }
        releaseSpeed(force:true)
        controlsLocked = true
        showFeedback(nil)
    }
    func selectFrame(_ mode:FrameMode,forNextFullscreen:Bool = false) {
        guard let source,!inPictureInPicture,!controlsLocked,!live,!audioOnly else { return }
        if forNextFullscreen {
            guard !inFullScreen,ownsKeyInput,!requestingPicture,!dlna.active,!dlna.busy,
                  !player.isExternalPlaybackActive,library?.showLogin == false,
                  UIApplication.shared.applicationState == .active else { return }
        } else if !inFullScreen { return }
        frames.set(mode,for:source.id)
        if UserDefaults.standard.bool(forKey:"rememberFrame") {
            UserDefaults.standard.set(mode.rawValue,forKey:"fullFrame")
        }
        applyFrame(force:true)
    }
    func refreshPlacedFrame(_ controller:AVPlayerViewController) {
        guard ownsDisplay(controller),!inPictureInPicture,controller.player === player else { return }
        applyFrame(force:true)
        if controller.isReadyForDisplay { updateBulletPlacement(controller) }
    }
    private func applyFrame(force:Bool = false) {
        guard let display else { return }
        let bounds = screenHost?.bounds.size ?? display.view.bounds.size
        let video = player.currentItem?.presentationSize ?? .zero
        let selected = inFullScreen && !live && !audioOnly ? frameMode : .fit
        let next = selected.gravity(full:inFullScreen,pip:inPictureInPicture,width:bounds.width,
            height:bounds.height,videoWidth:video.width,videoHeight:video.height)
        // Native-size and limit modes are smaller than the container. AVKit keeps its
        // own layout, so the surface is scaled uniformly instead of being resized.
        let scale = CGFloat(selected.viewportScale(full:inFullScreen,pip:inPictureInPicture,
            width:Double(bounds.width),height:Double(bounds.height),
            videoWidth:Double(video.width),videoHeight:Double(video.height)))
        let allowedZoom = !live && !audioOnly && !inPictureInPicture
        let zoom = allowedZoom ? zoomScale : 1
        let panX = zoom > 1.01 ? zoomPanX : 0
        let panY = (zoom > 1.01 ? zoomPanY : 0) + (inFullScreen && !inPictureInPicture ? episodeOffset : 0)
        let flip = videoFlip
        guard force || displayedFlip != flip || lastGravity != next || abs(lastScale - scale) > 0.001 || abs(lastZoomScale - zoom) > 0.001 || abs(lastZoomPanX - panX) > 0.001 || abs(lastZoomPanY - panY) > 0.001 else { return }
        displayedFlip = flip
        lastGravity = next
        lastScale = scale
        lastZoomScale = zoom
        lastZoomPanX = panX
        lastZoomPanY = panY
        switch next {
        case .fit: display.videoGravity = .resizeAspect
        case .fill: display.videoGravity = .resizeAspectFill
        case .stretch: display.videoGravity = .resize
        }
        let total = scale * CGFloat(zoom)
        if !flip.enabled && abs(total - 1) < 0.0001 && abs(panX) < 0.0001 && abs(panY) < 0.0001 {
            display.view.transform = .identity
        } else {
            display.view.transform = CGAffineTransform(translationX:CGFloat(panX),y:CGFloat(panY)).scaledBy(x:total*flip.x,y:total*flip.y)
        }
    }
    func resetZoom(animated:Bool = false) {
        zoomScale = 1
        zoomPanX = 0
        zoomPanY = 0
        settleFrame(animated:animated)
    }
    private func settleFrame(animated:Bool) {
        guard animated,!UIAccessibility.isReduceMotionEnabled,!UserDefaults.standard.bool(forKey:"reduceMotion") else {
            applyFrame(force:true)
            return
        }
        UIView.animate(withDuration:0.32,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,
                       options:[.beginFromCurrentState,.allowUserInteraction],animations:{ self.applyFrame(force:true) })
    }
    func resumeZoomGesture() {
        guard let view = display?.viewIfLoaded,view.layer.animationKeys()?.contains("transform") == true,
              let transform = view.layer.presentation()?.affineTransform(),lastScale > 0 else { return }
        view.layer.removeAnimation(forKey:"transform")
        zoomScale = min(PlayerZoom.maximum,max(PlayerZoom.minimum,Double(abs(transform.a) / lastScale)))
        zoomPanX = Double(transform.tx)
        zoomPanY = Double(transform.ty)
        applyFrame(force:true)
    }
    func pinchZoom(anchor:ViewportGesture.Sample,dx:Double,dy:Double,factor:Double,width:Double,height:Double) {
        guard width > 1,height > 1,factor.isFinite,factor > 0 else { return }
        let next = factor == 1 ? zoomScale : PlayerZoom.rubberBand(current:zoomScale,factor:factor)
        let p = PlayerZoom.pinch(x:zoomPanX,y:zoomPanY,centroid:(anchor.x,anchor.y),dx:dx,dy:dy,
                                 old:zoomScale,new:next,width:width,height:height)
        zoomScale = next
        zoomPanX = p.x
        zoomPanY = p.y
        applyFrame(force:true)
    }
    func panZoom(dx:Double,dy:Double,width:Double,height:Double) {
        guard zoomScale > 1.01 else { return }
        let p = PlayerZoom.pan(x:zoomPanX,y:zoomPanY,dx:dx,dy:dy,scale:zoomScale,width:width,height:height)
        zoomPanX = p.x; zoomPanY = p.y
        applyFrame(force:true)
    }
    func finishZoom(snap:Bool,width:Double,height:Double,animated:Bool) {
        let size = player.currentItem?.presentationSize ?? .zero
        let fill = PlayerZoom.fillScale(width:width,height:height,
                                        videoWidth:Double(size.width),videoHeight:Double(size.height))
        let result = PlayerZoom.release(scale:zoomScale,fill:fill,snap:snap)
        zoomScale = result.scale
        let p = PlayerZoom.pan(x:zoomPanX,y:zoomPanY,dx:0,dy:0,scale:zoomScale,width:width,height:height)
        zoomPanX = result.resetPan ? 0 : p.x
        zoomPanY = result.resetPan ? 0 : p.y
        settleFrame(animated:animated)
        if result.snappedToFill { showFeedback(.message("已铺满画面","arrow.up.left.and.arrow.down.right")) }
    }
    var videoPresentationAspect:Double? {
        PortraitWindowMotion.aspect(player.currentItem?.presentationSize ?? .zero)
    }
    var verticalVideo:Bool {
        if let aspect = videoPresentationAspect { return aspect < 1 }
        return source?.portrait == true
    }
    func tabletSurface(for key:String,detail:UUID) -> TabletFullscreenMotion.Surface? {
        guard seat.detail == detail,let historyScope,let pair = logPair,canMovePortraitOutput(for:key),
              !dlna.busy,let display,let window = display.viewIfLoaded?.window,
              let scene = window.windowScene,scene.activationState == .foregroundActive else { return nil }
        return .init(session:historyScope.session,detail:detail,pair:pair,scene:scene.session.persistentIdentifier,
                     host:ObjectIdentifier(display))
    }
    func canMovePortraitOutput(for key:String) -> Bool {
        guard source?.key == key,let display,display.player === player,
              let viewport = display.parent as? PlayerViewport,viewport.owner === self,
              display.viewIfLoaded?.window != nil,display.isReadyForDisplay,
              player.currentItem?.status == .readyToPlay,ready,firstFrame,!busy,error == nil else { return false }
        // AVKit owns external playback, PiP and HDR surfaces. An explicit
        // aspect override or an ongoing zoom must also keep its own transform.
        return !live && !audioOnly && !usingProjection && !player.isExternalPlaybackActive &&
            !inPictureInPicture && !requestingPicture && quality != 125 && quality != 126 &&
            frameMode == .fit && abs(zoomScale-1) < 0.001 && storyPrompt == nil && !storySwitching
    }
    var audioOnly = false
    @ObservationIgnored private var runner: Task<Void,Never>?
    @ObservationIgnored private var monitor: Task<Void,Never>?
    @ObservationIgnored private var comments: Task<Void,Never>?
    @ObservationIgnored private var bulletWindow = BulletWindow()
    @ObservationIgnored private var specialFiles:SpecialDanmakuSource?
    @ObservationIgnored private var specialRequestClock:DanmakuPlaybackTime?
    @ObservationIgnored private var specialReader:Task<Void,Never>? {
        didSet { if specialReader == nil { specialRequestClock = nil } }
    }
    private(set) var bulletWeightStatus = ""
    private var wantsCloudWeights:Bool { UserDefaults.standard.integer(forKey:"dmWeight") > 0 }
    func refreshBulletWeights() {
        guard ready,!storySwitching,let library,library.activeVideo === self,
              let identity = activeBulletSource,!identity.offline else { return }
        fetchBullets()
    }
    private func updateWeightStatus() {
        let message:String
        if let identity = bulletWindow.source,identity.offline {
            let count = localCopy?.resources?.cloudSegments?.count ?? 0
            message = count > 0 ? "离线缓存中有 \(count) 段带云端权重" : "此缓存没有云端权重，保留原弹幕"
        } else { message = bulletWindow.weightStatus }
        if message != bulletWeightStatus { bulletWeightStatus = message }
    }
    private var postDisabledFor:BulletWindow.Source?
    private var bulletRestriction:(source:BulletWindow.Source,reason:Danmaku.Restriction)? {
        didSet {
            guard let denied = bulletRestriction?.source,denied == heatDensitySource else { return }
            if let jumpSuggestion,highlights.contains(jumpSuggestion.time) { clearJumpSuggestion() }
            heatDensitySource = nil
            heatCache = nil
            heat = nil
            highlights = []
        }
    }
    func noteBulletRefusal(_ error:Error,target:BulletWindow.Source) {
        guard target == bulletSource,let reason = Danmaku.restriction(error) else { return }
        if reason == .postingDisabled {
            // The video does not allow posting. Existing rows remain readable.
            postDisabledFor = target
            return
        }
        bulletRestriction = (target,reason)
        resetBullets()
    }
    @ObservationIgnored private var bulletDurationGate = BulletDurationGate()
    @ObservationIgnored private var consumedCuts = Set<EpisodeCut.Kind>()
    @ObservationIgnored private var lastSaved = 0
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var lastCorrection = -Double.infinity
    private var audioSeek:UUID?
    @ObservationIgnored private var pausedAlignment = SoundSync.Paused()
    private var soundAnchor:SoundSync.Anchor {
        .init(pair:failurePair,output:outputRevision,seek:seekRevision,offset:syncOffset)
    }
    @ObservationIgnored private var audioRecovery = AudioRecovery()
    @ObservationIgnored private var finishToken: NSObjectProtocol?
    @ObservationIgnored private var failureTokens:[NSObjectProtocol] = []
    private var failurePair = UUID()
    @ObservationIgnored private var reportedDenial:NSError?
    @ObservationIgnored private var videoWatch = StallWatch()
    @ObservationIgnored private var audioWatch = StallWatch()
    @ObservationIgnored private var mainDeadline = PlaybackDeadline()
    @ObservationIgnored private var soundDeadline = PlaybackDeadline()
    @ObservationIgnored private var stallProbe:NWPathMonitor?
    @ObservationIgnored private var stallPath = PlaybackStallPath()
    @ObservationIgnored private var lastStallPath:NWPath?
    private func stopStallProbe() {
        resetStallNotice()
        stallProbe?.cancel()
        stallProbe = nil
        lastStallPath = nil
        stallPath = PlaybackStallPath()
    }
    private func watchStallPath() {
        guard !offline,!live,streams != nil else { stopStallProbe(); return }
        guard stallProbe == nil else { return }
        // Manual quality, the last tier and a disabled weak-network offer may
        // have no adaptive or preload monitor. They still need path identity.
        let probe = NWPathMonitor()
        stallProbe = probe
        probe.pathUpdateHandler = { [weak self,weak probe] path in
            Task { @MainActor in
                guard let self,let probe,self.stallProbe === probe else { return }
                let changed = self.lastStallPath != path
                self.lastStallPath = path
                if self.stallPath.observe(connected:path.status == .satisfied,pathChanged:changed) {
                    self.videoWatch.interrupt()
                    self.audioWatch.interrupt()
                    self.suspendWeakPlayback()
                }
            }
        }
        probe.start(queue:DispatchQueue(label:"BiliPai.playback.stall",qos:.utility))
    }
    private var mutedByUser = false
    @ObservationIgnored private var routeToken:NSObjectProtocol?
    @ObservationIgnored private var inactiveToken:NSObjectProtocol?
    @ObservationIgnored private var resumptionToken:NSObjectProtocol?
    private var interruption = PlaybackInterruption()
    private var audioHandoff:PlaybackAudioHandoff?
    private var manualAudio:PlaybackAudioHandoff.Manual?
    var audioContinueAction:PlaybackAudioHandoff.Manual.Action? {
        guard let manualAudio,!busy,ready,!requestedPlay,!playing,!buffering,
              !interruption.active,audioHandoff == nil,displacedIntent == nil,
              !requestingPicture,!inPictureInPicture,!usingProjection,!controlsLocked,
              !storySwitching,storyPrompt == nil,partSelection == nil,!changingLanguage,
              !sleepDeadlinePassed,sleepPausedPlayer != iteration,library?.sleepFinished == nil,
              handoffItemsReady,player.rate == 0,sound.rate == 0,error == nil,reportedDenial == nil,
              !queuedAudioPause,UIApplication.shared.applicationState == .active,
              live || duration <= 0 || clock < duration,
              Self.policyForOutput(AVAudioSession.sharedInstance()) == routeAudio.route else { return nil }
        return manualAudio.action(for:audioHandoffOwner,output:routeAudio.route,revision:outputRevision,label:routeLabel)
    }
    func answerAudioContinue(_ action:PlaybackAudioHandoff.Manual.Action,resume:Bool) {
        guard audioContinueAction == action else { return }
        if !resume { manualAudio = nil; return }
        startPlaying(restartAtEnd:false,confirmedOutput:action)
    }
    private func offerAudioContinue(_ owner:PlaybackAudioHandoff.Owner?,_ reason:PlaybackAudioHandoff.Manual.Reason) {
        guard let owner,owner.matches(audioHandoffOwner),!requestedPlay,!queuedAudioPause,
              !sleepDeadlinePassed,sleepPausedPlayer != iteration,!usingProjection,error == nil,
              reportedDenial == nil,storyPrompt == nil,!storySwitching else { return }
        var manual = PlaybackAudioHandoff.Manual(owner,reason)
        manual.bind(audioHandoffOwner)
        manualAudio = manual
    }
    @ObservationIgnored private var audioReturnTimeout:Task<Void,Never>?
    @ObservationIgnored private var audioPauseRevision:UInt = 0
    private(set) var syncOffset = 0
    private(set) var routeLabel = "未识别"
    @ObservationIgnored private var routeAudio = PlayerRouteAudioPolicy.Session()
    private var trackOutput:UUID { routeAudio.trackOutput(revision:outputRevision) }
    private func ownsTrackOutput(_ output:UUID) -> Bool {
        routeAudio.acceptsTrack(output,revision:outputRevision,observed:Self.policyForOutput(AVAudioSession.sharedInstance()))
    }
    private func renewedAudioRequest(_ streams:Streams) -> Int {
        guard streams.isDash,audioSwitch.pending == nil,!confirmingLanguage,!interruption.active,
              !usingProjection,!dlna.active,!player.isExternalPlaybackActive,ownsTrackOutput(trackOutput) else {
            return audioRequest
        }
        let next = routeAudio.replacement(audioRequest,
            enabled:UserDefaults.standard.bool(forKey:PlayerRouteAudioPolicy.key),
            available:Set(streams.sounds.map(\.id)),ordinary:streams.ordinary != nil)
        guard next != audioRequest,let sound = streams.selection(next,rate:rate).sound,
              !audioRecovery.failed.contains(sound.id) else { return audioRequest }
        return next
    }
    @ObservationIgnored private var manualSound:PlayerRouteAudioPolicy.Session.Choice?
    private(set) var deviceEffect:PlaybackSoundPreset?
    private(set) var supportsDeviceEffect = false
    private static func policyForOutput(_ session:AVAudioSession) -> PlayerRouteAudioPolicy {
        profileForRoute(session.currentRoute)
    }
    private static func profileForRoute(_ route:AVAudioSessionRouteDescription) -> PlayerRouteAudioPolicy {
        let ports = route.outputs
        guard let port = ports.first,ports.count == 1 else { return .init(.unknown) }
        switch port.portType {
        case .bluetoothA2DP,.bluetoothLE: return .init(.bluetooth,uid:port.uid)
        case .headphones: return .init(.wired,uid:port.uid)
        case .usbAudio: return .init(.usb,uid:port.uid)
        case .builtInSpeaker: return .init(.speaker)
        case .bluetoothHFP: return .init(.call)
        default:
            let identity = port.uid.trimmed.isEmpty ? "" : port.portType.rawValue + "/" + port.uid
            return .init(.other,uid:identity)
        }
    }
    func setDeviceEffect(_ effect:PlaybackSoundPreset?,revision:UUID) {
        guard revision == outputRevision,let key = routeAudio.route.effectKey,
              Self.policyForOutput(AVAudioSession.sharedInstance()) == routeAudio.route else { return }
        let prefs = UserDefaults.standard
        if let effect { prefs.set(effect.rawValue,forKey:key) }
        else { prefs.removeObject(forKey:key) }
        deviceEffect = effect
        refreshStereo()
    }
    func outputPolicyChanged() { routeAudio.settingsChanged() }
    private func routeRequest(_ streams:Streams) -> Int {
        guard let preferred = routeAudio.preferred else { return audioRequest }
        return routeAudio.route.choose(preferred,enabled:UserDefaults.standard.bool(forKey:PlayerRouteAudioPolicy.key),
            available:Set(streams.sounds.map(\.id)),ordinary:streams.ordinary != nil)
    }
    private func applyRoutePreference() -> Bool {
        guard partPhase.mayChangeTracks,!confirmingLanguage,
              routeAudio.canApply(now:ProcessInfo.processInfo.systemUptime),bluetoothFadeTask == nil,
              ready,!busy,!live,!offline,!usingProjection,!compatible,!checkingMP4,
              !player.isExternalPlaybackActive,!changingLanguage,!storySwitching,storyPrompt == nil,
              !interruption.active,audioHandoff == nil,!bluetoothResume.pending,!requestingPicture,
              qualitySwitch.pending == nil,audioSwitch.pending == nil,audioSeek == nil,pendingSeek == nil,
              let streams,streams.isDash,let library,owner == library.account?.id,
              historyScope == library.historyScope,!library.privacy.locked,error == nil else { return false }
        let next = routeAudio.manual == routeAudio.route ? (routeAudio.preferred ?? audioRequest) : routeRequest(streams)
        routeAudio.handled()
        guard next != audioRequest,let sound = streams.selection(next,rate:rate).sound,
              !audioRecovery.failed.contains(sound.id) else { return false }
        if sound == currentAudio {
            audioRequest = next
            audioHint = audioMessage(streams.selection(next,rate:rate))
            return false
        }
        changeAudio(next,automatic:true)
        return true
    }

    private var calibrationKey:String?
    var hasSeparateAudio:Bool { ready && sound.currentItem != nil && !audioOnly }
    private func audioTarget(_ video:Double) -> Double {
        SoundCalibration.position(video,offset:syncOffset,duration:duration)
    }
    // AVKit can pause or scrub between our periodic samples. During an app
    // seek the declared destination owns the clock until that seek completes.
    private func samplePosition() {
        guard ready,!live,error == nil,player.status != .failed,
              let position = PlayerRestart.sample(player.currentTime().seconds,
                  playable:player.currentItem?.status == .readyToPlay,seeking:pendingSeek != nil) else { return }
        // Online AVKit jumps are classified by SponsorPlaybackClock. Local
        // playback keeps its own immediate rewind rule.
        if offline,position < clock - 0.5 && !sponsorSegments.isEmpty {
            dismissSponsorSkip()
            sponsorMarker = nil
            sponsorCursor.seek(position,rows:sponsorSegments)
            applySponsorMute()
        }
        if storyPresentation.ended,player.rate > 0,position < duration - 0.2 {
            storyPresentation.replay()
        }
        clock = position
        requestedTime = position
    }
    private func syncToPicture() {
        guard hasSeparateAudio else { return }
        samplePosition()
        guard clock.isFinite else { return }
        soundDeadline.interrupt()
        alignAudio(to:audioTarget(clock))
    }
    // Capture the last visible instant before clearing a failed pair. Keep
    // both clocks unmodified during playback so DASH synchronization still
    // observes the real AVPlayer position. Do not rewind a kept picture.
    private func retainSwitchPosition() {
        guard !live,!offline,!audioOnly,!storySwitching,!usingProjection,!dlna.active else { return }
        let point:Double
        if let pending = qualitySwitch.pending,pending.target == currentVideo {
            point = pending.position
        } else if confirmingLanguage,let prior = voiceReturn,!prior.keptPicture,
                  prior.item == source?.key,prior.scope == historyScope {
            point = prior.position
        } else { return }
        let detached = inPictureInPicture || requestingPicture || player.isExternalPlaybackActive ||
            UIApplication.shared.applicationState != .active || display == nil
        let resume = PlaybackReissue.position(requestedTime,anchor:point,displayed:firstFrame,detached:detached)
        if resume != requestedTime { clock = resume; requestedTime = resume }
    }
    private func alignPausedSound() {
        guard ready,!busy,error == nil,hasSeparateAudio,!live,!usingProjection,!player.isExternalPlaybackActive,
              !dlna.active,!dlna.busy,!interruption.active,displacedIntent == nil,audioHandoff == nil,
              player.timeControlStatus == .paused,player.rate == 0,sound.rate == 0,
              player.currentItem?.status == .readyToPlay,sound.currentItem?.status == .readyToPlay,
              let picture = PlayerRestart.sample(player.currentTime().seconds,playable:true,seeking:pendingSeek != nil)
        else { return }
        let target = audioTarget(picture)
        guard pausedAlignment.claim(soundAnchor,target:target,audio:sound.currentTime().seconds,
                                    seeking:audioSeek != nil) else { return }
        alignAudio(to:target)
    }
    private func alignRunningSound(starting:Bool = false) -> Bool {
        guard hasSeparateAudio,!live,!usingProjection,!player.isExternalPlaybackActive,
              player.timeControlStatus == .playing,player.rate == rate,requestedPlay,!interruption.active,
              pendingSeek == nil,audioSeek == nil,sound.timeControlStatus == (starting ? .paused : .playing),
              sound.status == .readyToPlay,sound.currentItem?.status == .readyToPlay else { return false }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        guard let next = SoundSync.anchor(video:player.currentTime().seconds,rate:rate,
                                          offset:syncOffset,duration:duration) else { return false }
        let anchor = CMTimeAdd(now,CMTime(seconds:SoundSync.lead,preferredTimescale:1_000_000))
        // setRate(_:time:atHostTime:) requires explicit control of stalling.
        // Keep AVKit's video clock untouched. Pause, seek and a speed change
        // supersede the scheduled audio rate through the same AVPlayer.
        sound.automaticallyWaitsToMinimizeStalling = false
        sound.setRate(rate,time:CMTime(seconds:next,preferredTimescale:600),atHostTime:anchor)
        lastCorrection = ProcessInfo.processInfo.systemUptime
        soundDeadline.repositioned()
        return true
    }
    private func alignAudio(to target:Double) {
        guard let item = sound.currentItem,target.isFinite,target >= 0 else { return }
        let ticket = UUID(),anchor = soundAnchor
        audioSeek = ticket
        lastCorrection = ProcessInfo.processInfo.systemUptime
        soundDeadline.repositioned()
        sound.seek(to:CMTime(seconds:target,preferredTimescale:3000),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self,weak item] finished in
            Task { @MainActor in
                guard let self,let item,self.audioSeek == ticket,self.sound.currentItem === item else { return }
                self.audioSeek = nil
                guard self.soundAnchor == anchor else { return }
                self.soundDeadline.repositioned()
                if finished,self.requestedPlay,self.pendingSeek == nil { self.resumeAlignedSound(afterSeek:true) }
            }
        }
    }
    func calibrate(_ value:Int) {
        let session = AVAudioSession.sharedInstance()
        let profile = Self.policyForOutput(session)
        let currentKey = profile.syncKey ?? session.currentRoute.outputs.first.map { "playerOffset."+$0.portType.rawValue }
        guard hasSeparateAudio,routeAudio.route == profile,currentKey == calibrationKey else { return }
        syncOffset = SoundCalibration.normalize(value)
        if let calibrationKey { UserDefaults.standard.set(syncOffset,forKey:calibrationKey) }
        syncToPicture()
    }
    @ObservationIgnored private var bluetoothHistory = BluetoothPlaybackResume.RouteHistory()
    private var bluetoothResume = BluetoothPlaybackResume()
    @ObservationIgnored private var bluetoothOutputTimeout:Task<Void,Never>?
    @ObservationIgnored private var bluetoothFadeTask:Task<Void,Never>?
    @ObservationIgnored private var bluetoothFactor:Float = 1
    private var bluetoothEnabled:Bool {
        UserDefaults.standard.object(forKey:BluetoothPlaybackResume.key) as? Bool != false
    }
    private static func bluetoothRoute(_ route:AVAudioSessionRouteDescription?) -> BluetoothPlaybackResume.Route {
        guard let outputs = route?.outputs,outputs.count == 1,let port = outputs.first?.portType else { return .unknown }
        switch port {
        case .bluetoothA2DP,.bluetoothLE:return .media
        case .bluetoothHFP:return .call
        case .airPlay:return .unknown
        default:return .other
        }
    }
    // The track pair changes even for the same BV/CID when quality, audio
    // language or the CDN changes. Never attach an old edit to a new pair.
    struct ClipSession:Equatable {
        let key:String
        let visit,pair:UUID
        let scope:HistoryScope
        let totalMS:Int64
    }
    var clipSession:ClipSession? {
        guard !usesEditedSource else { return nil }
        guard ready,inFullScreen,!busy,!audioOnly,!live,!controlsLocked,!inPictureInPicture,
              !requestingPicture,!usingProjection,!externalVideo,error == nil,
              !storySwitching,story == nil,storyPrompt == nil,
              let library,library.activeVideo === self,!library.privacy.locked,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              let source,PlayerClipPermission.eligible(source),
              offline ? (localCopy?.item.key == source.key && localCopy?.item.clipAllowed == true)
                      : (detailConfirmed && streams?.clipRestricted == false),
              player.currentItem?.status == .readyToPlay,hasSeparateAudio == separateSound,
              !separateSound || sound.currentItem?.status == .readyToPlay,
              let total = PlayerClipRange.milliseconds(duration),total >= PlayerClipRange.minimumMS
        else { return nil }
        return ClipSession(key:source.key,visit:iteration,pair:failurePair,scope:historyScope,totalMS:total)
    }
    func exportClip(_ range:PlayerClipRange,mode:PlayerClipMode,session:ClipSession,to url:URL,
                    progress:@escaping @MainActor (Double) -> Void) async throws {
        guard session == clipSession,range.valid(totalMS:session.totalMS),
              let video = player.currentItem else { throw Failure("播放内容或剪辑范围已改变") }
        let other = sound.currentItem
        try await PlayerClipExporter.export(video:video.asset,audio:other?.asset,clip:range,
                                            audioOnly:mode == .m4a,destination:url,progress:progress)
        try Task.checkCancellation()
        guard session == clipSession,video === player.currentItem,other === sound.currentItem
        else { throw Failure("播放内容已切换，片段已作废") }
    }
    private var bluetoothTarget:BluetoothPlaybackResume.Target? {
        guard ready,!busy,!live,!usingProjection,!player.isExternalPlaybackActive,!interruption.active,error == nil,
              !dlna.busy,!dlna.active,audioHandoff == nil,!sleepDeadlinePassed,
              !storySwitching,storyPrompt == nil,let library,!library.privacy.locked,!library.showLogin,ownsMute(library),
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              let source,player.currentItem?.status == .readyToPlay else { return nil }
        // failurePair changes whenever the main item or its DASH sound is replaced.
        return .init(media:source.key,owner:historyScope,player:iteration,pair:failurePair)
    }
    func cancelBluetoothResume() {
        bluetoothOutputTimeout?.cancel()
        bluetoothOutputTimeout = nil
        bluetoothResume.clear()
        bluetoothFadeTask?.cancel()
        bluetoothFadeTask = nil
        if bluetoothFactor != 1 { bluetoothFactor = 1; adjustVolume(0) }
    }
    private func resolveBluetoothLoss(_ output:AVAudioSessionRouteDescription) {
        guard bluetoothResume.waitingForOutput else { return }
        let target = bluetoothTarget, enabled = bluetoothEnabled
        bluetoothResume.resolveOutput(Self.bluetoothRoute(output),empty:output.outputs.isEmpty,
            target:target,enabled:enabled,intent:castReturnIntent,revision:seekRevision,
            now:ProcessInfo.processInfo.systemUptime)
        if !bluetoothResume.waitingForOutput {
            bluetoothOutputTimeout?.cancel()
            bluetoothOutputTimeout = nil
            if !bluetoothResume.pending { cancelBluetoothResume() }
        }
    }
    private func lostAudioOutput(previous:BluetoothPlaybackResume.Route,current:BluetoothPlaybackResume.Route,
                                 emptyOutput:Bool = false) {
        let target = bluetoothTarget
        let active = requestedPlay && (playing || buffering || player.rate > 0 || player.timeControlStatus == .playing)
        let now = ProcessInfo.processInfo.systemUptime
        if current == .other || emptyOutput,!requestedPlay,player.rate == 0,sound.rate == 0,bluetoothEnabled,
           bluetoothResume.duplicateRemoval(target:target,now:now) { return }
        // Preserve unplug safety even during initial loading or a system interruption.
        let prompt = requestedPlay || audioHandoff != nil ? audioHandoffOwner : manualAudio?.owner
        pause()
        offerAudioContinue(prompt,.unplugged)
        bluetoothResume.disconnected(previous:previous,current:current,enabled:bluetoothEnabled,
            active:active,live:live,target:target,now:now,position:clock,revision:seekRevision,
            emptyOutputIntent:emptyOutput ? castReturnIntent : nil)
        if bluetoothResume.waitingForOutput {
            // A missing follow-up notification must not leave the native
            // controls muted or hold back route preferences indefinitely.
            bluetoothOutputTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                guard let self,self.bluetoothResume.waitingForOutput else { return }
                self.cancelBluetoothResume()
            }
        }
        if bluetoothResume.pending {
            // An AVKit or PiP resume may precede tick(). Protect both players
            // before that first frame without changing the user's stored volume.
            bluetoothFactor = 0
            adjustVolume(0)
        }
    }
    private func bluetoothSeekable(at time:Double) -> Bool {
        guard acceptsRemoteSeek,time >= 0,time < duration,!abLoop.isActive,pendingSeek == nil,
              let main = player.currentItem else { return false }
        func supports(_ item:AVPlayerItem,_ seconds:Double) -> Bool {
            if (item.asset as? AVURLAsset)?.playbackAddress.isFileURL == true { return true }
            let target = CMTime(seconds:seconds,preferredTimescale:600)
            return item.seekableTimeRanges.contains { CMTimeRangeContainsTime($0.timeRangeValue,time:target) }
        }
        guard supports(main,time) else { return false }
        return sound.currentItem.map { supports($0,audioTarget(time)) } ?? true
    }
    private func resumeBluetoothIfNeeded() {
        guard bluetoothResume.pending else { return }
        resolveBluetoothLoss(AVAudioSession.sharedInstance().currentRoute)
        guard bluetoothResume.pending else { return }
        samplePosition()
        let route = Self.bluetoothRoute(AVAudioSession.sharedInstance().currentRoute)
        let seekable = bluetoothResume.destination.map { bluetoothSeekable(at:$0) } ?? false
        let nativeRate = player.timeControlStatus == .playing ? Double(player.rate) : 0
        guard let target = bluetoothTarget,
              let plan = bluetoothResume.consume(target:target,enabled:bluetoothEnabled,route:route,
                  now:ProcessInfo.processInfo.systemUptime,position:clock,revision:seekRevision,
                  seekable:seekable,nativeRate:nativeRate) else { cancelBluetoothResume(); return }
        if let time = plan.rewind { seek(time) }
        // No independent audio seek or play command here. seek() aligns DASH
        // with the current route's calibration and the regular playback monitor.
        beginBluetoothFade(target:target,source:.resume)
    }
    private enum BluetoothFadeSource { case resume,call }
    private func beginBluetoothFade(target:BluetoothPlaybackResume.Target,source:BluetoothFadeSource) {
        guard bluetoothFadeTask == nil else { return }
        bluetoothFactor = 0
        adjustVolume(0)
        bluetoothFadeTask = Task { @MainActor [weak self] in
            var fade = BluetoothPlaybackResume.Fade()
            while !Task.isCancelled {
                guard self?.advanceBluetoothFade(&fade,target:target,source:source) == true else { return }
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            }
        }
    }
    private func advanceBluetoothFade(_ fade:inout BluetoothPlaybackResume.Fade,
                                      target:BluetoothPlaybackResume.Target,source:BluetoothFadeSource) -> Bool {
        if source == .resume,library?.privacy.locked != false { pause(); return false }
        let eligible = source == .resume ? bluetoothEnabled :
            Self.bluetoothRoute(AVAudioSession.sharedInstance().currentRoute) == .media
        guard bluetoothTarget == target,requestedPlay,eligible else {
            cancelBluetoothResume()
            return false
        }
        let output = sound.currentItem == nil || (audioSeek == nil && sound.timeControlStatus == .playing)
        let active = pendingSeek == nil && player.timeControlStatus == .playing && output
        let next = fade.advance(now:ProcessInfo.processInfo.systemUptime,running:active)
        if next != bluetoothFactor { bluetoothFactor = next; adjustVolume(0) }
        if bluetoothFactor >= 1 { bluetoothFadeTask = nil; return false }
        return true
    }
    // Compare output identity only in this process. Never save the device
    // name, unique identifier or route hash to the settings or logs.
    @ObservationIgnored private var headphoneOutputs:Set<Int> = []
    private(set) var outputRevision = UUID()
    private func protectOutput(_ session:AVAudioSession,force:Bool = false) {
        let active = Set(session.currentRoute.outputs.compactMap { port -> Int? in
            switch port.portType {
            case .headphones,.bluetoothA2DP,.bluetoothLE,.usbAudio,.bluetoothHFP:
                return port.uid.hashValue
            default: return nil
            }
        })
        let changed = active != headphoneOutputs
        headphoneOutputs = active
        let prefs = UserDefaults.standard
        if PlaybackSoundPreset.resetGain(prefs.float(forKey:PlaybackSoundPreset.gainKey),
            protected:prefs.object(forKey:PlaybackSoundPreset.safeKey) as? Bool != false,
            headphones:!active.isEmpty,changed:changed || force) {
            stereoTap?.disable()
            outputRevision = UUID()
            gainRequest = nil
            prefs.set(1.0,forKey:PlaybackSoundPreset.gainKey)
            library?.message = "耳机保护已将扩音还原为 1 倍"
        }
    }
    func updateProtection() {
        outputRevision = UUID()
        gainRequest = nil
        protectOutput(AVAudioSession.sharedInstance(),force:true)
        refreshStereo()
    }
    private struct GainRequest {
        let value,previous:Float
        let route,pair:UUID
    }
    private var gainRequest:GainRequest?
    private weak var blockedAmplification:AVPlayerItem?
    private var requestedMode:StereoPCM.Mode {
        var mode = StereoPCM.Mode.read()
        if let deviceEffect { mode.effect = deviceEffect }
        if let request = gainRequest,request.route == outputRevision,request.pair == failurePair,
           request.previous == mode.amplification { mode.amplification = request.value }
        return mode
    }
    var canAmplify:Bool {
        guard gainRequest == nil,stereoAllowed,let item = sound.currentItem ?? player.currentItem,
              item !== blockedAmplification,
              let asset = item.asset as? AVURLAsset,item.status == .readyToPlay else { return false }
        return StereoPCM.allowed(asset.playbackAddress,live:live,external:usingProjection)
    }
    func cancelAmplificationPreview() {
        guard gainRequest != nil else { return }
        gainRequest = nil
        outputRevision = UUID()
        stereoTap?.disable()
        refreshStereo()
    }
    func changeAmplification(_ value:Float,expected:Float,revision:UUID) {
        let target = PlaybackSoundPreset.gain(value)
        let current = StereoPCM.Mode.read().amplification
        guard outputRevision == revision,let library,!library.privacy.locked,expected == current else { return }
        if target == current { cancelAmplificationPreview(); return }
        if target < current {
            outputRevision = UUID()
            gainRequest = nil
            stereoTap?.disable()
            UserDefaults.standard.set(target,forKey:PlaybackSoundPreset.gainKey)
        } else {
            guard canAmplify,target-current < 0.051 else { return }
            // Never store an increase until samples actually passed through
            // the active tap, on the same item and the same output.
            gainRequest = GainRequest(value:target,previous:current,route:revision,pair:failurePair)
        }
        refreshStereo()
    }
    private func updateRoute(_ session:AVAudioSession) {
        choosingCDN = nil
        // Rebinding the same session must not throw away a delivered Stop.
        discardPendingRemote(preservingPause:true)
        discardWindowPause()
        removeStereoTap()
        outputRevision = UUID()
        gainRequest = nil
        blockedAmplification = nil
        protectOutput(session)
        let now = ProcessInfo.processInfo.systemUptime
        resolveBluetoothLoss(session.currentRoute)
        let recovered = bluetoothHistory.observe(Self.bluetoothRoute(session.currentRoute),pair:failurePair,now:now)
        // HFP -> A2DP / LE may occur during uninterrupted playback. Fade
        // both tracks without seeking, starting playback or requiring rewind.
        if recovered,requestedPlay,player.timeControlStatus == .playing,!bluetoothResume.pending,
           pendingSeek == nil,let target = bluetoothTarget {
            beginBluetoothFade(target:target,source:.call)
        }
        let profile = Self.policyForOutput(session)
        routeAudio.moved(to:profile,now:now)
        supportsDeviceEffect = profile.effectKey != nil
        deviceEffect = profile.effectKey.flatMap { UserDefaults.standard.string(forKey:$0) }
            .flatMap { PlaybackSoundPreset(rawValue:$0) }
        // Only the route class is shown in playback diagnostics.
        let port = session.currentRoute.outputs.first?.portType
        switch port {
        case .bluetoothA2DP: routeLabel = "蓝牙 A2DP"
        case .bluetoothHFP: routeLabel = "蓝牙通话"
        case .bluetoothLE: routeLabel = "蓝牙 LE"
        case .headphones: routeLabel = "有线耳机"
        case .usbAudio: routeLabel = "USB 音频"
        case .airPlay: routeLabel = "AirPlay"
        case .builtInSpeaker: routeLabel = "扬声器"
        case .builtInReceiver: routeLabel = "听筒"
        case .HDMI: routeLabel = "HDMI"
        default: routeLabel = "其他输出"
        }
        let legacy = port.map { "playerOffset."+$0.rawValue }
        let key = profile.syncKey ?? legacy
        guard key != calibrationKey else { return }
        calibrationKey = key
        let prefs = UserDefaults.standard
        let saved = key.flatMap { prefs.object(forKey:$0) as? Int }
        syncOffset = SoundCalibration.normalize(saved ?? legacy.map { prefs.integer(forKey:$0) } ?? 0)
        syncToPicture()
    }
    private func observeOutput(_ session:AVAudioSession) {
        updateRoute(session)
        guard routeToken == nil else { return }
        let token = iteration
        // iOS 27 separates the reason for deactivation from the later recommendation.
        // An activation change initiated by this app must not arm automatic playback.
        inactiveToken = NotificationCenter.default.addObserver(
            forName:AVAudioSession.didBecomeInactiveNotification,object:session,queue:.main
        ) { [weak self] event in
            guard let context = event.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                  context.source == .system else { return }
            MainActor.assumeIsolated {
                guard let self,self.iteration == token else { return }
                self.interruptionBegan()
            }
        }
        resumptionToken = NotificationCenter.default.addObserver(
            forName:AVAudioSession.resumptionRecommendationNotification,object:session,queue:.main
        ) { [weak self] event in
            let context = event.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let allowed = context?.recommendation == .shouldResume
            MainActor.assumeIsolated {
                guard let self,self.iteration == token else { return }
                self.interruptionEnded(allowed:allowed)
            }
        }
        routeToken = NotificationCenter.default.addObserver(forName:AVAudioSession.routeChangeNotification,object:session,queue:.main) { [weak self] note in
            let raw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            // Consume a disconnect on the same turn, before a pending load or
            // a later, explicit Play can overtake the notification.
            MainActor.assumeIsolated {
                guard let self,self.iteration == token else { return }
                let output = AVAudioSession.sharedInstance()
                let prior = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                let route = output.currentRoute
                let changed = raw == AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue
                let local = route.outputs.count == 1 && route.outputs.first?.portType == .builtInSpeaker
                let owned = self.library.map { self.ownsMute($0) } == true && !self.dlna.active && !self.dlna.busy
                let from = self.routeAudio.beforeChange(prior.map { Self.profileForRoute($0) })
                if raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    let current = Self.bluetoothRoute(route)
                    let pair = self.failurePair
                    let previous = self.bluetoothHistory.removed(prior.map { Self.bluetoothRoute($0) },
                        current:current,pair:pair,now:ProcessInfo.processInfo.systemUptime)
                    if !PlayerRouteAudioPolicy.callTransition(from:previous,to:current) {
                        self.lostAudioOutput(previous:previous,current:current,emptyOutput:route.outputs.isEmpty)
                    }
                } else if PlaybackAudioFocus.returnedToSpeaker(
                    configurationChanged:changed,hadReceiver:from.headphone,nowLocal:local,
                    owned:owned && !self.usingProjection && !self.player.isExternalPlaybackActive) {
                    // Some adapters emit only configurationChanged. Unplug
                    // safety also applies to wired and USB, rewind only to BT.
                    self.lostAudioOutput(previous:from.output == .bluetooth ? .media : .other,current:.other)
                } else if PlaybackAudioFocus.returnedToSpeaker(
                    configurationChanged:changed,
                    hadReceiver:from.output == .other ||
                        prior?.outputs.contains(where:{ $0.portType == .airPlay || $0.portType == .HDMI }) == true,
                    nowLocal:local,owned:owned) {
                    // Cancel pending resume as well, even if the old track
                    // was still buffering when the receiver disappeared.
                    let prompt = self.requestedPlay || self.audioHandoff != nil ? self.audioHandoffOwner : nil
                    self.pause()
                    self.offerAudioContinue(prompt,.unplugged)
                }
                self.refreshProjectionRemote(routeChanged:true)
                self.updateRoute(output)
                if let grant = self.audioHandoff,grant.authorizedAt != nil {
                    self.resumeAudioHandoff(grant)
                }
            }
        }
    }
    func applyAudioFocusPreference() {
        guard let library,source != nil,ready,error == nil,!library.privacy.locked,
              PlaybackAudioFocus.mayUpdate(owned:ownsMute(library),
                local:!dlna.active && !dlna.busy && !usingProjection && !player.isExternalPlaybackActive,
                interrupted:interruption.active,playing:player.timeControlStatus == .playing,
                mixing:PlaybackAudioFocus.mixes()) else { return }
        do { try PlaybackAudioFocus.configure(AVAudioSession.sharedInstance(),music:audioOnly) }
        catch { notice = "声音设置暂未生效，下次播放时将重试" }
    }
    private var audioHandoffOwner:PlaybackAudioHandoff.Owner? {
        guard let library,let historyScope,let source,ownsMute(library),
              historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked,!library.showLogin,!dlna.active,!dlna.busy,
              !player.isExternalPlaybackActive else { return nil }
        return .init(scope:historyScope,session:iteration,listening:audioOnly,
                     media:ready ? source.key : nil,pair:ready ? failurePair : nil)
    }
    private func cancelAudioHandoff() {
        if audioHandoff != nil { discardPendingRemote(preservingPause:true) }
        audioReturnTimeout?.cancel()
        audioReturnTimeout = nil
        audioHandoff = nil
    }
    private func interruptionBegan() {
        vibration.pause()
        guard !interruption.active else { return }
        routeAudio.interrupted()
        discardPendingRemote(preservingPause:true)
        defer { if televisionRemoteID == nil { updateNowPlaying() } }
        // A detached listener may still be observing the shared session.
        // Returning ownership to it later cannot authorize this old hint.
        let target = audioHandoffOwner
        let resumeAllowed = target != nil && !queuedAudioPause
        let wasPlaying = resumeAllowed && playing
        let intended = resumeAllowed && requestedPlay
        let prior = routeAudio.interruptionOrigin
        pause()
        releaseSpeed(force:true)
        interruption.begin(playing:wasPlaying,requested:intended)
        if let target,wasPlaying || intended {
            audioHandoff = PlaybackAudioHandoff(owner:target,output:prior)
        }
    }
    private func interruptionEnded(allowed:Bool) {
        defer { if televisionRemoteID == nil { updateNowPlaying() } }
        if interruption.active {
            if audioHandoff != nil,queuedAudioPause { pause() }
            discardPendingRemote(preservingPause:true)
        }
        guard interruption.active else {
            if !allowed,audioHandoff?.authorizedAt != nil { cancelAudioHandoff() }
            return
        }
        guard interruption.end(allowed:allowed),var grant = audioHandoff else {
            let prior = audioHandoff?.owner
            cancelAudioHandoff()
            if requestedPlay || player.rate != 0 || sound.rate != 0 { pause() }
            if !allowed { offerAudioContinue(prior,.interrupted) }
            return
        }
        grant.authorize(now:ProcessInfo.processInfo.systemUptime)
        audioHandoff = grant
        resumeAudioHandoff(grant)
    }
    private var handoffItemsReady:Bool {
        // "ready" means installed. AVFoundation can still be preparing the
        // picture or just the sound. A paused player need not have a frame.
        PlaybackAudioHandoff.prepared(installed:ready,
            main:player.status == .readyToPlay && player.currentItem?.status == .readyToPlay,
            separate:sound.currentItem.map { sound.status == .readyToPlay && $0.status == .readyToPlay },
            seeking:pendingSeek != nil || audioSeek != nil)
    }
    private func resumeAudioHandoff(_ grant:PlaybackAudioHandoff) {
        guard audioHandoff?.id == grant.id,!interruption.active else { return }
        if queuedAudioPause { pause(); return }
        // A phone call can outlive the page, login, background allowance
        // or listener queue. Consume the system hint once even on rejection.
        let finished = ready && !live && pendingSeek == nil && duration.isFinite &&
            duration > 0 && clock >= duration
        let keep = sessionExit(.read()).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture)
        let valid = source != nil && error == nil && storyPrompt == nil && !storySwitching &&
            library?.showLogin == false && !player.isExternalPlaybackActive && !bluetoothResume.pending &&
            !usingProjection && outgoingFailure == nil && reportedDenial == nil &&
            player.status != .failed && player.currentItem?.status != .failed &&
            (sound.currentItem == nil || (sound.status != .failed && sound.currentItem?.status != .failed)) &&
            !sleepDeadlinePassed &&
            PlaybackAudioFocus.canRestore(owned:library.map { ownsMute($0) } == true,
                unlocked:library?.privacy.locked == false,receiver:dlna.active || dlna.busy,
                background:playbackWindow == .background,keepAudio:keep,finished:finished)
        let route = Self.policyForOutput(AVAudioSession.sharedInstance())
        let recovery = grant.decision(owner:audioHandoffOwner,output:route,valid:valid,
                                      now:ProcessInfo.processInfo.systemUptime)
        let decision = PlaybackStart.resume(allowed:recovery != .cancel,valid:valid,
                                            ready:handoffItemsReady,waiting:ready || busy || awaitingSound)
        if recovery == .wait || decision == .pending {
            // Route, installation and readiness callbacks can finish this grant.
            // Neither event restarts its two-second deadline. Keep the
            // ordinary autoplay path disarmed until the final ownership check.
            requestedPlay = false
            if recovery != .wait { audioHandoff?.holdForItem(on:route) }
            guard audioReturnTimeout == nil else { return }
            audioReturnTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.seconds(PlaybackAudioHandoff.routeWindow)) }
                catch { return }
                guard let self,let current = self.audioHandoff,current.id == grant.id else { return }
                self.cancelAudioHandoff()
                self.offerAudioContinue(current.owner,.timeout)
                if self.televisionRemoteID == nil { self.updateNowPlaying() }
            }
            return
        }
        cancelAudioHandoff()
        guard decision == .play else {
            if requestedPlay || player.rate != 0 || sound.rate != 0 { pause() }
            if valid { offerAudioContinue(grant.owner,grant.output == route ? .timeout : .changed) }
            return
        }
        // An allowed continuation is not an explicit replay command.
        startPlaying(restartAtEnd:false,restoringAudio:(route,grant))
    }
    @ObservationIgnored private var refreshWork:Task<Void,Never>?
    private var refreshControl:PlaybackReissue.Control?
    private var currentRefreshOwner:PlaybackReissue.Control? {
        guard let owner = recoveryOwner,canReturnToLocalTrack,source?.episodeRestriction == nil,
              !inPictureInPicture,!requestingPicture,previewOwner == nil else { return nil }
        return .init(visit:owner.visit,session:owner.session,pair:failurePair,output:outputRevision,
                     detail:seat.detail,bv:owner.bv,cid:owner.cid)
    }
    var renewalControl:PlaybackReissue.Control? {
        guard let refreshControl,busy,!ready,stage == "refresh",error == nil,recoveryHint != nil,
              !controlsLocked,!interruption.active,audioHandoff == nil,!queuedAudioPause,
              refreshControl == currentRefreshOwner else { return nil }
        return refreshControl
    }
    func setRenewalPlayback(_ resume:Bool,for control:PlaybackReissue.Control) {
        guard UIApplication.shared.applicationState == .active,renewalControl == control,
              requestedPlay != resume else { return }
        if resume { play() } else { pause() }
        retryPoint?.play = requestedPlay
    }
    func seekDuringRenewal(_ seconds:Double,for control:PlaybackReissue.Control) {
        guard UIApplication.shared.applicationState == .active,
              let target = control.position(seconds,duration:duration,current:renewalControl),
              target != requestedTime else { return }
        movePlayhead(target,automatic:false,renewal:control)
    }
    @ObservationIgnored private var recovery = SourceRecovery()
    @ObservationIgnored private var missingMedia = MissingMediaFiles()
    @ObservationIgnored private var timeoutRecovery = PlayerTimeoutRecovery()
    @ObservationIgnored private var seekDeadline = LocalSeekDeadline()
    @ObservationIgnored private var audioSeekDeadline = LocalSeekDeadline()
    private(set) var seekRevision:UInt = 0
    private var qualitySwitch = TrackSwitchGate<Streams.Track>()
    private var audioSwitch = TrackSwitchGate<AudioChoiceState>()
    private(set) var recoveryHint:String?
    private var stallNotice:String?
    var recoveryMessage:String? {
        guard ready,!busy,error == nil,!live,!offline,!usingProjection,!inPictureInPicture,
              !player.isExternalPlaybackActive,!interruption.active,displacedIntent == nil,
              requestedPlay,!seekWaiting,!dlna.active else { return recoveryHint }
        return stallNotice ?? recoveryHint
    }
    private func resetStallNotice() {
        stallPath.clearNotice()
        if stallNotice != nil { stallNotice = nil }
    }
    private func companionOutput(_ item:AVPlayerItem) -> SoundSync.Output {
        let video = player.currentTime().seconds
        let waiting = sound.timeControlStatus == .waitingToPlayAtSpecifiedRate ||
            item.status == .unknown || item.isPlaybackBufferEmpty
        return SoundSync.output(target:video.isFinite ? audioTarget(video) : .nan,
            actual:sound.currentTime().seconds,waiting:waiting,seeking:audioSeek != nil,
            running:sound.timeControlStatus == .playing && sound.rate > 0)
    }
    private func updateStallNotice(_ main:AVPlayerItem) {
        guard stallProbe != nil,ready,requestedPlay,!queuedAudioPause,!changingLanguage,!storySwitching,
              !checkingMP4,pendingSeek == nil,storyPrompt == nil,let playerItem = player.currentItem,
              main === playerItem else { resetStallNotice(); return }
        let primary = player.timeControlStatus == .waitingToPlayAtSpecifiedRate || main.status == .unknown
        var companion:SoundSync.Output?
        if let track = sound.currentItem,
           PlaybackStallPath.companionExpected(mainRunning:player.timeControlStatus == .playing,
               pictureSeeking:false,pictureEmpty:main.isPlaybackBufferEmpty,
               position:player.currentTime().seconds,offset:syncOffset) {
            companion = companionOutput(track)
        }
        let message = stallPath.notice(now:ProcessInfo.processInfo.systemUptime,
            mainWaiting:primary,companionWaiting:companion == .buffering,aligning:companion == .aligning)
        if message != stallNotice { stallNotice = message }
    }
    @ObservationIgnored private var commands: [(MPRemoteCommand,Any)] = []
    @ObservationIgnored private var remoteSession:PlayerRemoteSession?
    @ObservationIgnored private var remoteInbox:PlayerRemoteInbox?
    private var queuedAudioPause:Bool {
        guard controlsThisSession,permitsSystemRemote,televisionRemoteID == nil,
              let remoteSession,let remoteInbox else { return false }
        return remoteInbox.hasPendingPause(in:remoteSession)
    }
    @ObservationIgnored private var remoteUpdateTime = 0.0
    @ObservationIgnored private var remoteBinding = UUID()
    @ObservationIgnored private var televisionRemoteID:UUID?
    @ObservationIgnored private var televisionTransition = false
    @ObservationIgnored private var televisionCommand:Task<Bool,Never>?
    @ObservationIgnored private var televisionPublication = PlayerTelevisionRemotePolicy()
    @ObservationIgnored private var remotePlaying = false
    @ObservationIgnored private var iteration = UUID()
    private(set) var postLoad = PlaybackPostLoad() {
        didSet {
            audienceTask?.cancel()
            audienceTask = nil
            audience = WatchingSession()
            audienceResult = nil
        }
    }
    @ObservationIgnored private var audience = WatchingSession()
    @ObservationIgnored private var audienceTask:Task<Void,Never>?
    private var audienceResult:(visit:WatchingSession.Visit,text:String)?
    func audienceVisit(_ item:Media,active:Bool) -> WatchingSession.Visit? {
        guard active,!audioOnly,!live,!inPictureInPicture,!requestingPicture,
              let library,library.activeVideo === self,!library.privacy.locked,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              source?.cid == item.cid,source?.bv == item.bv,
              let media = WatchingNow(item,enabled:true,active:true,ready:ready,offline:offline) else { return nil }
        return .init(media:media,scope:scope,generation:postLoad.id)
    }
    func audienceText(_ visit:WatchingSession.Visit?) -> String? {
        guard let visit,audienceResult?.visit == visit else { return nil }
        return audienceResult?.text
    }
    private func audienceCurrent(_ visit:WatchingSession.Visit) -> Bool {
        guard let source,let library,library.activeVideo === self,
              UIApplication.shared.applicationState == .active,
              UserDefaults.standard.bool(forKey:"showOnlineCount") else { return false }
        return audienceVisit(source,active:true) == visit
    }
    func setAudience(_ owner:UUID,visit:WatchingSession.Visit?) {
        let prior = audience.active
        if let visit,let source,audienceVisit(source,active:true) == visit {
            if visit != audience.visit { audienceResult = nil }
            audience.attach(owner,to:visit)
        } else {
            audience.attach(owner,to:nil)
        }
        guard audience.active != prior else { return }
        audienceTask?.cancel()
        audienceTask = nil
        guard let current = audience.active else { return }
        let plan = postLoad
        audienceTask = Task { @MainActor [weak self] in
            func currentPage() -> Bool {
                !Task.isCancelled && self?.audience.active == current && self?.audienceCurrent(current) == true
            }
            do { try await plan.wait(.audience) } catch { return }
            while currentPage() {
                do {
                    let params = ["bvid":current.media.bv,"cid":String(current.media.cid)]
                    let result = try await Service.shared.scopedRequest(.getOnlineCount,params,scope:current.scope)
                    guard currentPage() else { return }
                    if let text = WatchingNow.label(result) { self?.audienceResult = (current,text) }
                } catch is CancellationError { return }
                catch let issue as Failure where [401,412,429,451,-352,-412].contains(issue.code) {
                    guard currentPage() else { return }
                    self?.audience.refuse(current)
                    self?.audienceResult = nil
                    return
                } catch { /* Keep the last response for this exact visit. */ }
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
            }
        }
    }
    var qualities: [Int] { streams?.choices.map(\.id).filter { $0 > 0 } ?? [] }
    var live: Bool { source?.kind == .live }
    private(set) var liveQualities:[LiveQuality] = []
    private(set) var liveQuality = 0
    private(set) var liveLine = 0
    private(set) var liveProbes:[String:LiveProbe] = [:]
    private(set) var probingLive = false
    private var liveURLIndex = 0
    var liveLines:[LiveCandidate] {
        (liveResolved?.candidates ?? []).filter { $0.protocolName.contains("hls") && !$0.urls.isEmpty }
    }
    @ObservationIgnored private var liveResolved:LiveResolved?
    @ObservationIgnored private var liveBudget = LiveReloadBudget()
    @ObservationIgnored private var liveRequest:Task<Void,Never>?
    @ObservationIgnored private var liveTicket:UUID?
    @ObservationIgnored private var probeTicket:UUID?
    var label: String { source?.title ?? "" }
    private var startedAt = 0
    // resetPlayback rotates iteration before it pauses the old items.
    // Keep the history identity until that final pause has been recorded.
    @ObservationIgnored private var progressVisit = UUID()
    @ObservationIgnored private var reportingEnd = false
    @ObservationIgnored private var heartbeat = PlaybackHeartbeat()
    private var owner: Int?
    @ObservationIgnored private var historyScope:HistoryScope?
    @ObservationIgnored private var preparedInfo:(key:String,response:Wire)?
    func playerInfo(for media:Media) async throws -> Wire {
        let token = iteration
        guard let scope = historyScope,let library else { throw CancellationError() }
        func validate() throws {
            try Task.checkCancellation()
            guard token == iteration,scope == historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  source?.key == media.key,source?.bv == media.bv,source?.cid == media.cid else { throw CancellationError() }
        }
        try validate()
        if let preparedInfo,preparedInfo.key == media.key {
            self.preparedInfo = nil
            if CaptionLoadPolicy.belongs(preparedInfo.response,bv:media.bv,cid:media.cid) {
                return preparedInfo.response
            }
        }
        let start = postLoad
        try await start.wait(.playerInfo)
        try validate()
        guard start == postLoad else { throw CancellationError() }
        let data = try await Service.shared.scopedRequest(.getPlayerInfo,["bvid":media.bv,"cid":String(media.cid)],scope:scope,signed:true)
        guard start == postLoad else { throw CancellationError() }
        try validate()
        guard CaptionLoadPolicy.belongs(data,bv:media.bv,cid:media.cid) else {
            throw Failure("播放器信息与当前分 P 不符，请重新获取")
        }
        return data
    }
    private(set) var onlineRequested = false
    @ObservationIgnored private var cachedAdvance:Task<Void,Never>?
    var audioBarID:UUID? {
        guard audioOnly,library?.listener === self,original != nil else { return nil }
        return iteration
    }
    // Navigation only needs to know that there is a usable item. The
    // timestamp is sampled by the visible title and on explicit handoff.
    var audioBarMedia:Media? {
        guard audioBarID != nil,let source,let library,historyScope == library.historyScope,
              owner == library.account?.id,ready,error == nil,!busy,!offline,!live,!usingProjection,
              !inPictureInPicture,!requestingPicture,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              VideoUpNext.eligible(source),source.cid > 0 else { return nil }
        return source
    }
    var audioBarPoint:AudioBarPolicy.Moment? {
        guard let source = audioBarMedia else { return nil }
        return .init(source,clock:clock,duration:duration,online:onlineRequested,playing:toggleWillPause)
    }
    func audioBarOnExit(seat token:UUID,navigating:Bool) -> AudioBarPolicy.Session? {
        guard let library,let source,let scope = historyScope,seat.detail == token,
              supportedAudioBarExit,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              library.activeVideo === self,!library.temporaryListening,!library.privacy.locked,
              UIApplication.shared.applicationState == .active,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return nil }
        let behavior = sessionExit(.read())
        let mode = behavior.miniMode
        guard AudioBarPolicy.activate(
            enabled:UserDefaults.standard.object(forKey:AudioBarPolicy.enabledKey) as? Bool != false,
            valid:VideoUpNext.eligible(source) && source.cid > 0,live:live,
            miniOrPicture:library.mini != nil || library.pictureOwner != nil || inPictureInPicture || requestingPicture,
            navigating:navigating,inAppMini:mode == .inApp || mode == .both,stop:behavior == .stop)
        else { return nil }
        samplePosition()
        guard let moment = AudioBarPolicy.Moment(source,clock:clock,duration:duration,
                                                online:onlineRequested,playing:false) else { return nil }
        return .init(id:UUID(),scope:scope,bookmark:moment)
    }
    private var supportedAudioBarExit:Bool {
        supportsMini && firstFrame && !offline && !portraitPager && !dlna.active && !dlna.busy &&
            displacedIntent == nil && !interruption.active && !storySwitching && !watchLater
    }
    func listeningPosition(_ target:Media) -> Int? {
        guard let source,let library,ready,!busy,!live,!audioOnly,error == nil,
              source.key == target.key,source.cid > 0,library.activeVideo === self,
              historyScope == library.historyScope,owner == library.account?.id,
              !offline || (!library.privacy.locked && library.stored.contains(where:{ $0.id == source.key })) else { return nil }
        samplePosition()
        return OfflineParts.listenPosition(from:source,to:target,seconds:clock,duration:duration)
    }
    private nonisolated static func checkedParts(_ item:Media,stored:[SavedVideo]) async -> [Media] {
        OfflineParts.queue(item,stored:stored) { copy in
            !Task.isCancelled && copy.playableFiles &&
                (copy.id != item.key || CacheTransfer.completeLegacyTracks(copy))
        }
    }
    // OfflineVideoPlayerScreen rebuilds on completion as well as on entry.
    // Keep file I/O out of rendering and reject stale scans after an account,
    // episode, or cache index change.
    private func playableParts(_ item:Media,library:Library) async throws -> [Media] {
        let token = iteration
        while true {
            try Task.checkCancellation()
            let revision = library.storedRevision
            let rows = await Self.checkedParts(item,stored:library.stored)
            try Task.checkCancellation()
            guard iteration == token,source?.key == item.key,historyScope == library.historyScope,
                  owner == library.account?.id else { throw CancellationError() }
            guard !library.privacy.locked else { throw Failure("缓存已锁定，请解锁后再试") }
            if revision == library.storedRevision { return rows }
        }
    }
    private func installParts(_ rows:[Media],current:Media,library:Library) {
        parts = OfflineParts.parts(rows)
        episodeGuide = EpisodeGuide(Wire(),media:current,parts:parts)
        if audioOnly { library.refreshOfflineQueue(rows,current:current) }
    }
    struct CachedListVisit {
        let id:UUID
        let playback:UUID
        let scope:HistoryScope
        let copy:SavedVideo
    }
    var cachedListVisit:CachedListVisit? {
        guard offline,ready,!busy,error == nil,!audioOnly,!live,!controlsLocked,
              !inPictureInPicture,!requestingPicture,!usingProjection,!dlna.active,!dlna.busy,
              !player.isExternalPlaybackActive,!storySwitching,storyPrompt == nil,
              !interruption.active,displacedIntent == nil,seat.detail != nil,
              let library,library.ready,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let copy = localCopy,source?.key == copy.id,
              let main = player.currentItem?.asset as? AVURLAsset,
              main.url.isFileURL,main.url.standardizedFileURL == copy.video.standardizedFileURL else { return nil }
        if let file = copy.audio {
            guard let audio = sound.currentItem?.asset as? AVURLAsset,
                  audio.url.isFileURL,audio.url.standardizedFileURL == file.standardizedFileURL else { return nil }
        } else if sound.currentItem != nil { return nil }
        return .init(id:failurePair,playback:iteration,scope:scope,copy:copy)
    }
    var hasEpisodePanel:Bool {
        offline && !audioOnly ? cachedListVisit != nil : episodeGuide.available
    }
    private func cachedTarget(_ selection:SavedVideo,visit:CachedListVisit) -> (Library,SavedVideo)? {
        guard UIApplication.shared.applicationState == .active,!queuedAudioPause,!sleepDeadlinePassed,
              !scrubbingTimeline,partSelection == nil,let library,let current = cachedListVisit,
              current.id == visit.id,current.playback == visit.playback,current.scope == visit.scope,
              OfflinePlaylistPolicy.matches(visit.copy,current.copy),selection.id != current.copy.id,
              library.stored.contains(where:{ OfflinePlaylistPolicy.matches(current.copy,$0) }),
              !library.downloading.contains(selection.id),!library.discarding.contains(selection.id) else { return nil }
        let candidates = library.stored.filter { $0.id == selection.id }
        guard candidates.count == 1,let target = candidates.first,
              OfflinePlaylistPolicy.matches(selection,target) else { return nil }
        return (library,target)
    }
    func selectCached(_ selection:SavedVideo,visit:CachedListVisit) -> Bool {
        guard let (library,target) = cachedTarget(selection,visit:visit),target.playableFiles else { return false }
        // A choice from All Downloads doesn't inherit a watch-later list,
        // remote playlist or a network continuation belonging to the old BV.
        cachedAdvance?.cancel()
        cachedAdvance = nil
        watchLater = false
        playlist = []
        start(target.item,library:library,part:target.item.cid,continuing:true,forcedPlay:true,
              cacheOnly:true,selectedEpisode:true)
        return true
    }
    func removeCached(_ selection:SavedVideo,visit:CachedListVisit) -> Bool {
        guard let (library,target) = cachedTarget(selection,visit:visit),
              library.listener.source?.key != target.id,library.mini?.engine.source?.key != target.id,
              library.pictureOwner?.delegate.engine.source?.key != target.id else { return false }
        // Use the same cache manager as the download list. It owns the
        // folder, index and listening queue. No player deletes a path itself.
        library.removeDownload(target)
        guard !library.stored.contains(where:{ $0.id == target.id }) else { return false }
        if OfflinePlaylistPolicy.sameGroup(visit.copy.item,target.item) {
            parts.removeAll { $0.id == target.item.cid }
            episodeGuide = EpisodeGuide(Wire(),media:visit.copy.item,parts:parts)
        }
        playlist.removeAll { $0.key == target.id }
        return true
    }
    var canLeaveCache:Bool {
        guard offline,!busy,!live,!audioOnly,!inPictureInPicture,!usingProjection,!storySwitching,
              !controlsLocked,let source,let library,!library.privacy.locked,
              historyScope == library.historyScope,owner == library.account?.id else { return false }
        return CacheJob.canPlayOnline(source)
    }
    func leaveCache() {
        guard canLeaveCache,let source,let library else { return }
        samplePosition()
        let at = PlayerRestart.position(max(clock,requestedTime),duration:duration) ?? 0
        let resume = ready ? playing || buffering : true
        beginPlayback(source,library:library,jump:at,part:source.cid,continuing:true,forcedPlay:resume,
                      online:true,reloadPosition:max(clock,requestedTime))
    }
    func reloadFullscreenVideo(pair:UUID) {
        guard pair == logPair,canStartTrackChange,ready,!busy,!live,!audioOnly,!offline,
              !usingProjection,!dlna.active,!dlna.busy,!storySwitching,storyPrompt == nil,
              !changingLanguage,!checkingMP4,!controlsLocked,inFullScreen,
              !interruption.active,displacedIntent == nil,
              let video = source,video.kind == .video,video.episode == 0,
              video.interactive != true,video.episodeRestriction == nil,video.cid > 0,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              owner == library.account?.id,historyScope == library.historyScope else { return }
        samplePosition()
        let at = PlayerRestart.position(clock,duration:duration) ?? 0
        beginPlayback(video,library:library,jump:at,part:video.cid,continuing:true,forcedPlay:requestedPlay,
                      online:true,reloadPosition:clock)
    }
    private func retryForCurrentPart() -> PlayerRestart.Retry? {
        guard let library,let source,let scope = historyScope,ownsMute(library),
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.showLogin,!library.privacy.locked,!live,!offline,!audioOnly,
              !usingProjection,!dlna.active,!dlna.busy,!storySwitching,storyPrompt == nil,
              !compatible,!checkingMP4,previewOwner == nil else { return nil }
        if let retryPoint,retryPoint.matches(source,scope:scope) { return retryPoint }
        guard streams != nil,let currentVideo else { return nil }
        let prior = voiceReturn.flatMap {
            $0.item == source.key && $0.scope == scope && $0.menu == voiceMenu ? $0 : nil
        }
        let quality = prior?.video.id ?? qualitySwitch.pending?.previous.id ?? currentVideo.id
        let resume = (requestedPlay || player.rate > 0) && !queuedAudioPause && !sleepDeadlinePassed &&
            !interruption.active && audioHandoff == nil
        return .init(item:source,scope:scope,quality:quality,mode:effectiveVideoMode,
            language:prior?.previous.language ?? language,position:requestedTime,play:resume)
    }
    private var interruptedReturn:VideoPartSwitchPolicy.Interrupted?
    var partRecoveryChoices:VideoPartSwitchPolicy.Interrupted? {
        guard let choice = interruptedReturn,let source,let library,library.activeVideo === self,ownsMute(library),
              canRetryPlayback,ordinaryLoad,!ready,!portraitPager,!controlsLocked,
              !inPictureInPicture,!requestingPicture,!player.isExternalPlaybackActive,!usingProjection,
              !dlna.active,!dlna.busy,!storySwitching,storyPrompt == nil,!compatible,
              !interruption.active,displacedIntent == nil,audioHandoff == nil,partSelection == nil,
              let retryPoint,retryPoint.matches(source,scope:library.historyScope),
              choice.accepts(scope:library.historyScope,visit:iteration,item:source,
                  parts:videoDetailSnapshot == nil ? [choice.previous,choice.requested] : parts,issue:loadIssue)
        else { return nil }
        return choice
    }
    func retryPartReturn(_ choice:VideoPartSwitchPolicy.Interrupted,requested:Bool,defaults:Bool = false) {
        guard UIApplication.shared.applicationState == .active,choice == partRecoveryChoices,
              let library,let source,let point = retryPoint else { return }
        if !requested {
            retryPlayback(defaults:defaults)
            return
        }
        // Never resume the failed destination at the old part's clock.
        var target = source
        target.cid = choice.requested.id
        target.duration = choice.requested.duration
        target.progress = 0
        target.viewedAt = 0
        let resume = point.play && !queuedAudioPause && !sleepDeadlinePassed &&
            sleepPausedPlayer != iteration && library.sleepFinished == nil
        library.playbackCooldown.retry(source.bv,shown:loadHold)
        beginPlayback(target,library:library,jump:choice.jump,part:target.cid,continuing:true,
                      forcedPlay:resume,online:true,selectedEpisode:true)
    }
    func retry() { retryPlayback(defaults:false) }
    private func retryPlayback(defaults:Bool) {
        guard canRetryPlayback,let library,let selected = source,owner == library.account?.id else { return }
        if error != nil,let retryPoint {
            guard retryPoint.matches(selected,scope:library.historyScope),historyScope == retryPoint.scope,
                  !library.privacy.locked,!library.showLogin,ownsMute(library),
                  !audioOnly,!offline,!live,!usingProjection,!dlna.busy,!dlna.active else {
                notice = "播放会话已变化，请重新打开视频"
                return
            }
            let position = retryPoint.position(duration:duration)
            let resume = retryPoint.play && !sleepDeadlinePassed && !queuedAudioPause &&
                !interruption.active && audioHandoff == nil && sleepPausedPlayer != iteration &&
                library.sleepFinished == nil
            library.playbackCooldown.retry(selected.bv,shown:loadHold)
            beginPlayback(selected,library:library,jump:Int(position),part:retryPoint.cid,
                          continuing:true,forcedPlay:resume,online:true,selectedEpisode:true,
                          reloadPosition:position,retry:defaults ? retryPoint.reselecting() : retryPoint)
            return
        }
        if offline {
            guard !library.privacy.locked else { notice = "请解锁后再打开缓存"; return }
            guard library.stored.contains(where:{ $0.id == selected.key }) else {
                offlineRetry = false
                error = "缓存已移除，请重新选择播放方式"
                return
            }
        }
        let confirmed = currentPartReload(selected) != nil || (stage != "view" && stage != "start")
        let samePart = PlayerRestart.part(selected,confirmed:confirmed)
        let at = selected.interactive == true || live ? nil : PlayerRestart.position(max(clock,requestedTime),duration:duration)
        if ordinaryLoad { library.playbackCooldown.retry(selected.bv,shown:loadHold) }
        beginPlayback(selected,library:library,audioOnly:audioOnly,jump:at,part:onlineRequested ? selected.cid : samePart,
                      continuing:true,online:onlineRequested,cacheOnly:offline,reloadPosition:max(clock,requestedTime))
    }
    func reloadAfterLogin() -> Bool {
        guard let library,let selected = source else { return true }
        if historyScope != library.historyScope || owner != library.account?.id {
            reversedCollections = []
            partOrder = VideoPartOrderPolicy()
            queueRevision = nil; previousQueueKey = nil
            recommendations = []
        }
        if owner == library.account?.id {
            if historyScope != library.historyScope { stop(); return false }
            return true
        }
        // Never take a private playlist, account progress or an interactive branch to a new login.
        guard owner == nil,library.account != nil,playlist.isEmpty,!offline,!watchLater,!audioOnly,
              selected.interactive != true else { stop(); return false }
        let at = live ? nil : PlayerRestart.position(max(clock,requestedTime),duration:duration) ?? (ready ? 0 : nil)
        let part = PlayerRestart.part(selected,confirmed:stage != "view" && stage != "start")
        let autoplay:Bool? = ready ? playing || buffering : nil
        start(selected,library:library,jump:at,part:part,forcedPlay:autoplay,online:onlineRequested)
        return true
    }

    @ObservationIgnored private var videoDetailSnapshot:VideoMetadata?
    @ObservationIgnored private var partSelectionWork:Task<Void,Never>?
    private var partSelection:VideoPartSwitchPolicy.Selection?
    private var failedPart:VideoPartSwitchPolicy.Retry?
    var partRetry:VideoPartSwitchPolicy.Retry? {
        guard let failedPart,partPhase == .idle,!awaitingPartOutput,firstFrame,
              !controlsLocked,canStartTrackChange,!changingLanguage,choosingCDN == nil,
              failedPart.accepts(partOrigin,parts:parts) else { return nil }
        return failedPart
    }
    func dismissPartRetry(_ ticket:VideoPartSwitchPolicy.Retry) {
        if failedPart == ticket { failedPart = nil }
    }
    func retryPart(_ ticket:VideoPartSwitchPolicy.Retry) {
        guard ticket == partRetry,let source,let library,library.activeVideo === self,
              !expireSleepTimer(),!sleepDeadlinePassed else { return }
        // Only run the normal preparation path. A stale menu must not fall
        // through to beginPlayback and tear down the restored player.
        _ = preparePart(source,library:library,cid:ticket.target,jump:ticket.jump,forced:nil,online:true)
    }
    private struct OutgoingFailure {
        let id = UUID()
        let owner:VideoPartSwitchPolicy.Outgoing
        var picture:Bool
        var sound:Bool
        var reason:NSError?
    }
    @ObservationIgnored private var outgoingFailure:OutgoingFailure?
    var pendingPartCID:Int? { partSelection?.cid }
    var pendingPartToken:UUID? { partSelection?.id }
    var pendingPartProgress:VideoPartSwitchPolicy.Progress? {
        guard let pending = partSelection,pending.origin == partOrigin,
              let page = parts.first(where:{ $0.id == pending.cid }) else { return nil }
        return .init(id:pending.id,number:page.number,stage:pending.stage)
    }
    func cancelPartRequest(_ token:UUID?) {
        guard let pending = partSelection,pending.canCancel(token,at:partOrigin) else { return }
        cancelPartSelection()
        showFeedback(.message("已取消切换分 P","xmark.circle"))
    }
    private func partStage(_ stage:VideoPartSwitchPolicy.Progress.Stage,for selected:VideoPartSwitchPolicy.Selection) {
        guard partSelection?.id == selected.id,partSelection?.stage != stage else { return }
        partSelection?.stage = stage
    }
    private struct PartItems {
        let plan:VideoPartSwitchPolicy.Preroll
        let routes:VideoPartSwitchPolicy.Routes
        let path:NWPathMonitor
        let preparedPath:NWPath
        let profile:PlayerRouteAudioPolicy
        let picture:AVPlayerItem
        let audio:AVPlayerItem?
    }
    private struct PartCheckpoint {
        let item:Media
        let streams:Streams
        let mode:AdaptiveVideoPolicy.Mode
        let codecs:VideoCodecSession
        let track:Streams.Track
        let sound:Streams.Sound?
        let request:Int
        let profile:PlayerRouteAudioPolicy
        let routes:PlaybackReissue.PartRoutes
        let position:Double
        let revision:Int

        func recoverable(at now:TimeInterval) -> Bool {
            switch routes.availability(at:now) {
            case .ready: return true
            case .expired: return streams.isDash && track.id > 0
            case .unavailable: return false
            }
        }
        func renewed(_ response:Streams,rate:Float,now:TimeInterval) -> Self? {
            guard streams.isDash,response.isDash,response.language == streams.language,
                  !streams.castRestricted || response.castRestricted,
                  !streams.clipRestricted || response.clipRestricted,
                  response.duration <= 0 || position < Double(response.duration),
                  let usable = response.compatible(with:VideoCodec.available.subtracting(codecs.failed)),
                  let renewedVideo = PlaybackReissue.matching(track,in:usable,codecs:codecs) else { return nil }
            let renewedAudio = usable.selection(request,rate:rate).sound
            guard sound?.id == renewedAudio?.id,sound?.kind == renewedAudio?.kind,
                  let eligible = PlaybackReissue.PartRoutes(picture:renewedVideo,sound:renewedAudio,
                    activeVideo:renewedVideo.urls,activeAudio:renewedAudio?.track.urls ?? [],missing:routes.retired),
                  eligible.active(at:now) != nil else { return nil }
            return Self(item:item,streams:usable,mode:mode,codecs:codecs,track:renewedVideo,sound:renewedAudio,
                request:request,profile:profile,routes:eligible,position:position,revision:revision)
        }
        func allowsReturn(on network:PlaybackQualityMode.Connection?,profile:PlayerRouteAudioPolicy) -> Bool {
            (sound == nil || self.profile == profile) &&
                VideoPartSwitchPolicy.Path.allowsReturn(track.id,dash:streams.isDash,mode:mode,
                    network:network,saver:PlaybackQualityMode.saver())
        }
    }
    private struct PartOpening {
        let guardID:VideoPartSwitchPolicy.Opening
        let previous:PartCheckpoint?
        let detail:VideoMetadata
        let jump:Int?
    }
    private var partOpening:PartOpening?
    // Output confirmation and permission to roll back have different
    // lifetimes. Losing a rollback checkpoint is never a successful frame.
    private var awaitingPartOutput = false
    private var partPhase:VideoPartSwitchPolicy.Phase {
        .init(pending:partSelection != nil,awaitingOutput:awaitingPartOutput,needsSound:awaitingSound)
    }
    // A second part tap can supersede the first one. Track menu actions
    // still refer to the displayed part and must never cancel the new CID.
    private func allowPartTrackChange() -> Bool {
        if confirmingLanguage {
            showFeedback(.message("正在确认配音和画面，请稍候","clock"))
            return false
        }
        guard let message = partPhase.message else { return true }
        showFeedback(.message(message,"clock"))
        return false
    }

    private func partCheckpoint(before target:Media,revision:Int) -> PartCheckpoint? {
        guard !usesEditedSource else { return nil }
        if let opening = partOpening {
            // A fast third tap cannot turn an unconfirmed second part into
            // the recovery destination. Retain only the last committed part.
            guard let prior = opening.previous,prior.revision == revision,prior.item.bv == target.bv,
                  prior.item.cid != target.cid,prior.recoverable(at:Date.now.timeIntervalSince1970),
                  opening.guardID.accepts(scope:historyScope,visit:iteration,pair:failurePair,
                      response:streams?.response,output:trackOutput,detail:seat.detail,bv:source?.bv,
                      cid:source?.cid,seek:seekRevision,now:ProcessInfo.processInfo.systemUptime)
            else { return nil }
            return prior
        }
        guard outgoingFailure == nil,!confirmingLanguage,!awaitingPartOutput,
              let source,source.bv == target.bv,source.cid != target.cid,source.cid > 0,
              let streams,let track = currentVideo,let videoURL = videoHosts.first,
              firstFrame,player.status == .readyToPlay,player.currentItem?.status == .readyToPlay,
              (player.currentItem?.asset as? AVURLAsset)?.playbackAddress == videoURL,
              (sound.currentItem?.asset as? AVURLAsset)?.playbackAddress == audioHosts.first,
              sound.currentItem == nil || sound.currentItem?.status == .readyToPlay,
              pendingSeek == nil,audioSeek == nil,qualitySwitch.pending == nil,audioSwitch.pending == nil,
              currentAudio == streams.selection(audioRequest,rate:rate).sound else { return nil }
        samplePosition()
        guard clock.isFinite,clock >= 0,clock < Double(Int.max),
              duration <= 0 || clock < duration - 0.2,
              let routes = PlaybackReissue.PartRoutes(picture:track,sound:currentAudio,
                  activeVideo:videoHosts,activeAudio:audioHosts,missing:missingMedia) else { return nil }
        let snapshot = PartCheckpoint(item:source,streams:streams,mode:effectiveVideoMode,codecs:codecs,
            track:track,sound:currentAudio,request:audioRequest,profile:routeAudio.route,routes:routes,
            position:clock,revision:revision)
        return snapshot.recoverable(at:Date.now.timeIntervalSince1970) ? snapshot : nil
    }

    // A ready AVPlayerItem alone does not mean a separate DASH track
    // is present, selected or synchronized with the new picture.
    private func localOutputReady(_ main:AVPlayerItem,detachedFrame:Bool = false) -> Bool {
        guard player.currentItem === main,player.status == .readyToPlay,main.status == .readyToPlay,
              main.error == nil,player.error == nil,reportedDenial == nil else { return false }
        let secondary = audioOnly ? player : sound
        let track = secondary.currentItem
        let requiresSound = audioOnly || currentAudio != nil || track != nil
        let readySound = requiresSound && track?.status == .readyToPlay && secondary.status == .readyToPlay &&
            track?.error == nil && secondary.error == nil &&
            track?.tracks.contains(where:{ $0.isEnabled && $0.assetTrack?.mediaType == .audio }) == true
        let delta = audioOnly ? 0 : sound.currentTime().seconds - audioTarget(player.currentTime().seconds)
        return VideoPartSwitchPolicy.Opening.confirmed(frame:audioOnly || firstFrame || detachedFrame,
            seeking:pendingSeek != nil || audioSeek != nil,playing:requestedPlay || player.rate > 0,
            requiresSound:requiresSound,soundReady:readySound,
            soundPlaying:secondary.timeControlStatus == .playing && secondary.rate > 0,
            soundDelta:delta,mainPlaying:player.timeControlStatus == .playing && player.rate > 0)
    }
    private func observePartOpening(_ main:AVPlayerItem) {
        guard awaitingPartOutput else { return }
        let away = inPictureInPicture || player.isExternalPlaybackActive ||
            UIApplication.shared.applicationState == .background
        let detached = away && main.presentationSize.width > 0 && main.presentationSize.height > 0 &&
            player.timeControlStatus == .playing && player.rate > 0 &&
            main.tracks.contains(where:{ $0.isEnabled && $0.assetTrack?.mediaType == .video })
        if localOutputReady(main,detachedFrame:detached) {
            if let opening = partOpening,!away,partSelection == nil,
               opening.guardID.accepts(scope:historyScope,visit:iteration,pair:failurePair,
                   response:streams?.response,output:trackOutput,detail:seat.detail,bv:source?.bv,
                   cid:source?.cid,seek:seekRevision,now:ProcessInfo.processInfo.systemUptime),
               let part = parts.first(where:{ $0.id == source?.cid }),part.number > 0,
               library?.activeVideo === self,library?.privacy.locked == false,library?.showLogin == false,
               UIApplication.shared.applicationState == .active,!controlsLocked {
                showFeedback(.message("已切换至 P\(part.number)","checkmark.circle"))
            }
            awaitingPartOutput = false
            partOpening = nil
            if firstFrame { confirmDrawerSelection() }
            return
        }
        guard let opening = partOpening else { return }
        let valid = opening.guardID.accepts(scope:historyScope,visit:iteration,pair:failurePair,
            response:streams?.response,output:trackOutput,detail:seat.detail,bv:source?.bv,cid:source?.cid,
            seek:seekRevision,now:ProcessInfo.processInfo.systemUptime)
        if !valid || away || UIApplication.shared.applicationState != .active { partOpening = nil }
    }

    // Called after both error logs and the service revision have returned.
    // Re-enter the normal detail lifecycle for the old part. Merely swapping
    // AVPlayerItem here would leave history, subtitles and commands on the
    // failed CID. A restored part never receives another return checkpoint.
    private func restorePreviousPart(revision:Int,picture:MissingMediaFiles.Report,secondary:MissingMediaFiles.Report) -> Bool {
        guard let opening = partOpening,partSelection == nil,reportedDenial == nil,
              VideoPartSwitchPolicy.Opening.permitsReturn(picture:picture,sound:secondary,
                  videoURL:(player.currentItem?.asset as? AVURLAsset)?.playbackAddress,
                  audioURL:(sound.currentItem?.asset as? AVURLAsset)?.playbackAddress,now:Date.now.timeIntervalSince1970),
              let library,library.activeVideo === self,!library.showLogin,!library.privacy.locked,
              owner == library.account?.id,historyScope == library.historyScope,
              opening.guardID.accepts(scope:historyScope,visit:iteration,pair:failurePair,
                  response:streams?.response,output:trackOutput,detail:seat.detail,bv:source?.bv,
                  cid:source?.cid,seek:seekRevision,now:ProcessInfo.processInfo.systemUptime),
              !audioOnly,!offline,!live,!portraitPager,!dlna.active,!dlna.busy,!usingProjection,
              !inPictureInPicture,!requestingPicture,!player.isExternalPlaybackActive,
              !storySwitching,storyPrompt == nil,!changingLanguage,!checkingMP4,
              !interruption.active,displacedIntent == nil,audioHandoff == nil,
              UIApplication.shared.applicationState == .active,!sleepDeadlinePassed,
              sleepPausedPlayer != iteration,library.sleepFinished == nil else { return false }
        // The open can fail after a Wi-Fi handover, even if the original
        // manifest and AVPlayerItem were both ready on the old route.
        guard let path = stallProbe?.currentPath,path.status == .satisfied else { return false }
        let network = Self.playbackConnection(path)
        guard let prior = opening.previous,prior.revision == revision,prior.item.bv == source?.bv,prior.item.cid != source?.cid,
              prior.allowsReturn(on:network,profile:Self.policyForOutput(AVAudioSession.sharedInstance())),
              prior.recoverable(at:Date.now.timeIntervalSince1970),
              prior.streams.selection(prior.request,rate:rate).sound == prior.sound,
              opening.detail.parts.contains(where:{ $0.id == prior.item.cid }) else { return false }
        let resume = requestedPlay && !queuedAudioPause
        partOpening = nil
        let failed = opening.detail.parts.first { $0.id == source?.cid }
        let replacement = PreparedPart(items:nil,detail:opening.detail,item:prior.item,streams:prior.streams,
            revision:revision,scope:opening.guardID.scope,network:network,codecs:prior.codecs,
            inherited:nil,history:nil,previous:nil,returning:prior)
        beginPlayback(prior.item,library:library,jump:Int(prior.position),part:prior.item.cid,
                      continuing:true,forcedPlay:resume,online:true,selectedEpisode:true,preparedPart:replacement)
        if let failed {
            returningRetry = (failed,opening.jump)
        }
        notice = "新分 P 未能正常播放，正在返回之前的分 P"
        return true
    }

    private var returningRetry:(page:Part,jump:Int?)?
    // Finish the return in resolve's cancellable load. Once the prior CID
    // owns the visit it may renew its own DASH pair exactly once. Never
    // mix a new voice with the previous video or retry as another account.
    private func returningPart(_ saved:PartCheckpoint,scope:HistoryScope,library:Library,
                               probe:NWPathMonitor?) async throws -> PartCheckpoint {
        let visit = iteration,output = trackOutput,seek = seekRevision
        func ownsReturn() -> Bool {
            guard !Task.isCancelled,iteration == visit,ownsTrackOutput(output),seekRevision == seek,
                  self.library === library,library.activeVideo === self,source?.key == saved.item.key,
                  scope == historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  owner == library.account?.id,!library.privacy.locked,!library.showLogin,
                  !usingProjection,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
                  !requestingPicture,!inPictureInPicture,!interruption.active,displacedIntent == nil,
                  audioHandoff == nil,!sleepDeadlinePassed,sleepPausedPlayer != iteration,
                  library.sleepFinished == nil,UIApplication.shared.applicationState == .active,
                  let path = probe?.currentPath,path.status == .satisfied else { return false }
            return saved.allowsReturn(on:Self.playbackConnection(path),
                profile:Self.policyForOutput(AVAudioSession.sharedInstance()))
        }
        if let probe {
            for _ in 0..<6 {
                if probe.currentPath.status == .satisfied { break }
                try await Task.sleep(for:.milliseconds(50))
            }
        }
        guard await Service.shared.playbackRevision == saved.revision,ownsReturn() else {
            throw Failure("网络、播放会话或输出设备已变化，请重新选集")
        }
        let now = Date.now.timeIntervalSince1970
        if saved.routes.active(at:now) != nil { return saved }
        guard saved.recoverable(at:now),recovery.renewExpired() else {
            throw Failure("原分 P 暂无可用线路，请重新选集")
        }
        notice = "原分 P 的播放地址已过期，正在刷新音视频线路"
        let media = saved.item,quality = saved.track.id,voice = saved.streams.language,version = saved.revision
        let preference = saved.codecs.preference(.playback(.standard))
        let refreshed = try await Self.partRead(8000) {
            try await Service.shared.replacementStreams(for:media,quality:quality,language:voice,
                preference:preference,discovering:false,scope:scope,revision:version)
        }
        guard await Service.shared.playbackRevision == version,ownsReturn(),
              let result = saved.renewed(refreshed,rate:rate,now:Date.now.timeIntervalSince1970) else {
            throw Failure("原分 P 的画质、配音或播放条件发生变化，请重新选集")
        }
        return result
    }
    private struct PreparedPart {
        let items:PartItems?
        let detail:VideoMetadata
        let item:Media
        let streams:Streams
        let revision:Int
        let scope:HistoryScope
        let network:PlaybackQualityMode.Connection
        let codecs:VideoCodecSession
        let inherited:AdaptiveVideoPolicy.Part?
        let history:Wire?
        let previous:PartCheckpoint?
        let returning:PartCheckpoint?
        var backward = false
    }
    private var partOrigin:VideoPartSwitchPolicy.Origin? {
        guard let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let source,source.kind == .video,source.episode == 0,
              !audioOnly,!portraitPager,!offline,!live,!usingProjection,!compatible,!checkingMP4,
              !dlna.busy,!dlna.active,!inPictureInPicture,!requestingPicture,!player.isExternalPlaybackActive,
              !interruption.active,displacedIntent == nil,!storySwitching,storyPrompt == nil,
              source.interactive != true,ready,!busy,error == nil,reportedDenial == nil,
              UIApplication.shared.applicationState == .active else { return nil }
        return .init(scope:historyScope,visit:iteration,pair:failurePair,detail:seat.detail,
                     bv:source.bv,cid:source.cid,seek:seekRevision)
    }
    func cancelPartSelection() {
        guard partSelection != nil || partSelectionWork != nil else { return }
        partSelection = nil
        partSelectionWork?.cancel()
        partSelectionWork = nil
        resumeOutgoingFailure()
    }
    // A second tap cancels the old task and assigns a new target on this
    // same actor turn. Wait for it before deciding who owns the failure.
    private func resumeOutgoingFailure() {
        guard let id = outgoingFailure?.id else { return }
        Task { @MainActor [weak self] in
            guard let self,let held = self.outgoingFailure,held.id == id else { return }
            let scope = self.library?.historyScope
            let action = held.owner.action(scope:scope,visit:self.iteration,pair:self.failurePair,
                bv:self.source?.bv,cid:self.source?.cid,pending:self.partSelection != nil,
                denied:self.reportedDenial != nil)
            if action == .wait { return }
            self.outgoingFailure = nil
            guard action != .discard,self.ready else { return }
            guard action != .stop,let library = self.library,library.activeVideo === self,
                  self.historyScope == scope,self.owner == library.account?.id,
                  !library.privacy.locked,!library.showLogin else {
                self.finishRecovery("原分 P 的会话或权限已变化，请重新打开视频",code:0)
                return
            }
            self.recover(video:held.picture,sound:held.sound,error:held.reason)
        }
    }
    private nonisolated static func partRead<Value:Sendable>(_ milliseconds:Int,
        operation:@escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of:Value.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for:.milliseconds(milliseconds))
                throw Failure("获取分 P 信息超时，请稍后重试")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
    // A slow optional history request must not hold up a usable media
    // response. The existing progress endpoint also uses a 3 second timeout.
    private nonisolated static func partHistory(_ fields:[String:String],scope:HistoryScope) async -> Wire? {
        try? await partRead(3000) {
            try await Service.shared.historyCall(.progress,fields,scope:scope)
        }
    }
    private func preparePartManifest(_ item:Media,probe:NWPathMonitor,selected:VideoPartSwitchPolicy.Selection,
                                     inherited:AdaptiveVideoPolicy.Part?,voice:String,preference:TrackPreference,
                                     revision:Int,began:TimeInterval) async throws -> (Streams,Int) {
        var lookup = VideoPartSwitchPolicy.Lookup(began:began)
        let scope = selected.origin.scope
        while !Task.isCancelled,selected.current(partSelection,at:partOrigin) {
            let now = ProcessInfo.processInfo.systemUptime
            guard let left = lookup.remainingMS(at:now) else { throw Failure("获取分 P 播放地址超时，请稍后重试") }
            let path = probe.currentPath
            if path.status != .satisfied {
                partStage(.offline,for:selected)
                try await Task.sleep(for:.milliseconds(min(100,left)))
                continue
            }
            let normal = Self.playbackConnection(path).initial(.standard,portrait:false,video:true)
            let mode = inherited?.effectiveRequest(saving:normal.saving) ?? normal
            let quality = mode.discoveryQuality
            partStage(lookup.retried ? .reconnect : .manifest,for:selected)
            do {
                let result = try await Self.partRead(left) {
                    try await Self.partStreams(item,quality:quality,language:voice,preference:preference,
                                               discovering:true,revision:revision,scope:scope)
                }
                guard lookup.remainingMS(at:ProcessInfo.processInfo.systemUptime) != nil else {
                    throw Failure("获取分 P 播放地址超时，请稍后重试")
                }
                return (result,quality)
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard !Task.isCancelled,selected.current(partSelection,at:partOrigin) else { throw CancellationError() }
                let latest = probe.currentPath
                guard lookup.retry(error as NSError,changed:latest.status != .satisfied || latest != path,
                                   now:ProcessInfo.processInfo.systemUptime) else { throw error }
                partStage(.reconnect,for:selected)
                // Let the monitor deliver the new path before requesting
                // the same CID and voice with the new network's policy.
                try await Task.sleep(for:.milliseconds(150))
            }
        }
        throw CancellationError()
    }
    private func preparePartItems(_ target:Media,streams initialStreams:Streams,progress:Wire?,jump:Int?,
                                  inherited:AdaptiveVideoPolicy.Part?,library:Library,
                                  probe:NWPathMonitor,initialQuality:Int,codecs:VideoCodecSession,
                                  selected:VideoPartSwitchPolicy.Selection,revision:Int) async throws
                                  -> (PartItems,PlaybackQualityMode.Connection,Streams) {
        let began = ProcessInfo.processInfo.systemUptime
        var link = VideoPartSwitchPolicy.Path(began:began)
        var previousPath:NWPath?
        var streams = initialStreams
        let defaults = UserDefaults.standard
        let scope = selected.origin.scope
        var routes = VideoPartSwitchPolicy.Routes(item:target.key,session:scope.session)
        var pictureStart = began,audioStart = began
        var prior:VideoPartSwitchPolicy.Preroll?
        var picture:VideoQualityStandby?
        var audio:VideoQualityStandby?
        var checked:VideoPartSwitchPolicy.Preroll?
        func discardPair() {
            picture?.stop(); audio?.stop()
            picture = nil; audio = nil; prior = nil; checked = nil
        }
        defer { discardPair() }
        while !Task.isCancelled,selected.current(partSelection,at:partOrigin),self.library === library {
            let path = probe.currentPath
            let next = path.status == .satisfied ? Self.playbackConnection(path) : nil
            let samePath = previousPath == path
            previousPath = path
            switch link.update(next,now:ProcessInfo.processInfo.systemUptime,samePath:samePath) {
            case .wait:
                partStage(.offline,for:selected)
                discardPair()
                try await Task.sleep(for:.milliseconds(100))
                continue
            case .restart:discardPair()
            case .prepare:break
            case .expired:throw Failure("所选分 P 的网络或音视频准备超时")
            }
            guard let network = next else { continue }
            let normal = network.initial(defaults,portrait:false,video:true)
            let policy = inherited?.effectiveRequest(saving:normal.saving) ?? normal
            if streams.isDash,link.needsSaver(initial:initialQuality,policy:policy,tiers:streams.choices.map(\.id)) {
                partStage(.saver,for:selected)
                discardPair()
                let voice = streams.language
                let preference = codecs.preference(.playback(defaults))
                let quality = policy.request
                // A route change cannot repeatedly query the platform. Use
                // exactly this user's current part and voice and keep the
                // shorter of the optional lookup and remaining tap budgets.
                let left = 10 - (ProcessInfo.processInfo.systemUptime - began)
                guard left > 0 else { throw Failure("切换网络时分 P 准备超时") }
                let limit = min(1500,max(1,Int(left * 1000)))
                let extra = try await withThrowingTaskGroup(of:Streams.self) { group in
                    group.addTask {
                        try await Service.shared.replacementStreams(for:target,quality:quality,language:voice,
                            preference:preference,discovering:false,scope:scope,revision:revision)
                    }
                    group.addTask {
                        try await Task.sleep(for:.milliseconds(limit))
                        throw Failure("移动网络下获取省流画质超时")
                    }
                    defer { group.cancelAll() }
                    guard let response = try await group.next() else { throw CancellationError() }
                    return response
                }
                guard extra.isDash,extra.language == voice,
                      let merged = streams.addingVideos(extra).compatible(with:VideoCodec.available.subtracting(codecs.failed)),
                      merged.choices.contains(where:{ $0.id <= quality }) else {
                    throw Failure("当前网络要求省流画质，但所选分 P 未提供可用的低档位")
                }
                streams = merged
                continue
            }
            guard let video = Self.startupVideo(streams,key:policy.key,saving:policy.saving,codecs:codecs) else {
                throw Failure("所选分 P 没有可用的画质或编码")
            }
            guard VideoPartSwitchPolicy.Path.allows(video.id,dash:streams.isDash,policy:policy) else {
                throw Failure("当前网络要求省流画质，所选分 P 未提供对应档位")
            }
            let request = routeAudio.route.choose(TrackPreference.saved(defaults).audio,
                enabled:defaults.bool(forKey:PlayerRouteAudioPolicy.key),available:Set(streams.sounds.map(\.id)),
                ordinary:streams.ordinary != nil)
            let choice = streams.selection(request,rate:rate)
            guard !streams.isDash || streams.sounds.isEmpty || choice.sound != nil else {
                throw Failure("所选分 P 没有适用于当前倍速的音轨")
            }
            let remember = defaults.object(forKey:"remember") as? Bool ?? true
            let mayRead = scope.shouldRead(item:target,remember:remember,privateMode:defaults.bool(forKey:"privateMode"),
                enabled:defaults.object(forKey:"cloudResume") as? Bool != false,jump:jump,watchLater:watchLater)
            let saved = remember ? max(0,library.savedPosition(target)) : 0
            let remote = mayRead ? progress.flatMap { HistoryScope.resumeSeconds($0,cid:target.cid) } : nil
            let total = Double(streams.duration > 0 ? streams.duration : target.duration)
            guard VideoPartSwitchPolicy.fits(jump,duration:total) else {
                throw Failure("目标视频的时长已变化，此时间点无法播放")
            }
            let position = VideoPartSwitchPolicy.startPosition(jump:jump,local:saved,remote:remote,duration:total)
            let now = Date.now.timeIntervalSince1970
            var pictures = routes.candidates(video.urls,audio:false,now:now)
            let soundURLs = choice.sound?.track.urls ?? []
            var sounds = routes.candidates(soundURLs,audio:true,now:now)
            if let ranked = measuredRoutes(for:target,scope:scope,path:path,track:video,sound:choice.sound,
                                           eligible:pictures,audio:sounds,wall:now) {
                pictures = ranked.video
                sounds = ranked.audio
            }
            guard let first = pictures.first,choice.sound == nil || !sounds.isEmpty else {
                let missing = (pictures.isEmpty ? video.urls : []) + (sounds.isEmpty ? soundURLs : [])
                guard routes.renewIfExpired(missing,now:now) else {
                    throw Failure("所选分 P 的音视频没有可用的备用线路")
                }
                discardPair()
                partStage(.renew,for:selected)
                showFeedback(.message("分 P 地址已过期，正在重新获取","arrow.clockwise"))
                let voice = streams.language
                let left = 10 - (ProcessInfo.processInfo.systemUptime - began)
                guard left > 0 else { throw Failure("刷新分 P 播放地址超时") }
                let preference = codecs.preference(.playback(defaults))
                let fresh = try await Self.partRead(max(1,Int(left * 1000))) {
                    try await Service.shared.replacementStreams(for:target,quality:policy.discoveryQuality,
                        language:voice,preference:preference,discovering:true,scope:scope,revision:revision)
                }
                guard !Task.isCancelled,selected.current(partSelection,at:partOrigin),self.library === library else {
                    throw CancellationError()
                }
                guard fresh.language == voice,let usable = fresh.compatible(with:VideoCodec.available.subtracting(codecs.failed)) else {
                    throw Failure("所选分 P 的配音或编码已经变化")
                }
                guard VideoPartSwitchPolicy.Routes.keepsSound(required:choice.sound != nil,
                    dash:usable.isDash,hasSounds:!usable.sounds.isEmpty) else {
                    throw Failure("刷新后未找到所选分 P 的音轨，请重试")
                }
                streams = usable
                continue
            }
            let plan = VideoPartSwitchPolicy.Preroll(picture:first,audio:sounds.first,
                position:position,offset:syncOffset,speed:rate,output:trackOutput)
            if plan != prior {
                if prior?.keepsPicture(plan) != true || (prior?.audio == nil) != (plan.audio == nil) {
                    picture?.stop()
                    let main = asset(plan.picture)
                    if plan.audio == nil { main.audioTimePitchAlgorithm = .spectral }
                    picture = VideoQualityStandby(main)
                    pictureStart = ProcessInfo.processInfo.systemUptime
                }
                if prior?.keepsSound(plan) != true {
                    audio?.stop()
                    audio = plan.audio.map { url in
                        let item = asset(url,voice:true)
                        item.audioTimePitchAlgorithm = .spectral
                        return VideoQualityStandby(item)
                    }
                    audioStart = ProcessInfo.processInfo.systemUptime
                }
                prior = plan
                checked = nil
            }
            guard let picture else { throw CancellationError() }
            let v = picture.preparedForPart(at:Double(position),rate:rate,requiring:.video)
            let targetTime = SoundCalibration.position(Double(position),offset:plan.offset,duration:total)
            let a = audio?.preparedForPart(at:targetTime,rate:rate,requiring:.audio) ?? false
            partStage(.preroll(picture:v,separate:audio != nil,audio:a),for:selected)
            let elapsed = ProcessInfo.processInfo.systemUptime
            let replacePicture = VideoPartSwitchPolicy.Routes.shouldReplace(start:pictureStart,now:elapsed,ready:v,
                failed:picture.failed,hasBackup:pictures.count > 1)
            let replaceAudio = audio != nil && VideoPartSwitchPolicy.Routes.shouldReplace(start:audioStart,
                now:elapsed,ready:a,failed:audio?.failed == true,hasBackup:sounds.count > 1)
            if replacePicture || replaceAudio {
                partStage(.route,for:selected)
                let imageReport = await Self.mediaStatus(picture.diagnosticItem)
                let soundReport = await Self.mediaStatus(audio?.diagnosticItem)
                let currentRevision = await Service.shared.playbackRevision
                guard !Task.isCancelled,currentRevision == revision,
                      selected.current(partSelection,at:partOrigin),self.library === library else {
                    throw CancellationError()
                }
                let imageError = picture.preparationError,soundError = audio?.preparationError
                let wall = Date.now.timeIntervalSince1970
                if let code = VideoPartSwitchPolicy.Routes.refusal(status:imageReport.code,error:imageError,
                        url:plan.picture,now:wall) ?? VideoPartSwitchPolicy.Routes.refusal(
                        status:soundReport.code,error:soundError,url:plan.audio,now:wall) {
                    throw Failure("平台限制了分 P 媒体请求，请检查登录状态或稍后重试",code)
                }
                let updated = probe.currentPath
                let latest = Self.playbackConnection(updated).initial(defaults,portrait:false,video:true)
                let mode = inherited?.effectiveRequest(saving:latest.saving) ?? latest
                let requested = routeAudio.route.choose(TrackPreference.saved(defaults).audio,
                    enabled:defaults.bool(forKey:PlayerRouteAudioPolicy.key),available:Set(streams.sounds.map(\.id)),
                    ordinary:streams.ordinary != nil)
                guard plan.acceptsReport(pathUnchanged:updated.status == .satisfied && updated == path,
                    sameSelection:mode == policy && requested == request,
                    output:trackOutput,speed:rate,offset:syncOffset) else {
                    discardPair()
                    continue
                }
                if !PlaybackCDN.allowed(plan.picture,now:wall) ||
                   plan.audio.map({ !PlaybackCDN.allowed($0,now:wall) }) == true { continue }
                // The original timeout may have cleared during fetchErrorLog.
                // Re-sample each track independently, including its target
                // position and selected media type, before retiring any URL.
                let sampled = ProcessInfo.processInfo.systemUptime
                let dropPicture = replacePicture && VideoPartSwitchPolicy.Routes.shouldReplace(
                    start:pictureStart,now:sampled,
                    ready:picture.preparedForPart(at:Double(position),rate:rate,requiring:.video),
                    failed:picture.failed,hasBackup:pictures.count > 1)
                let dropAudio = replaceAudio && VideoPartSwitchPolicy.Routes.shouldReplace(
                    start:audioStart,now:sampled,
                    ready:audio?.preparedForPart(at:targetTime,rate:rate,requiring:.audio) == true,
                    failed:audio?.failed == true,hasBackup:sounds.count > 1)
                guard dropPicture || dropAudio else { continue }
                if dropPicture {
                    guard VideoPartSwitchPolicy.Routes.canRetry(status:imageReport.code,error:imageError,
                              decoder:Self.decoderFailed(imageError),stalled:!picture.failed) else {
                        throw Failure("无法准备所选分 P 的画面")
                    }
                    routes.retire(plan.picture,audio:false)
                }
                if dropAudio,let url = plan.audio {
                    guard VideoPartSwitchPolicy.Routes.canRetry(status:soundReport.code,error:soundError,
                              decoder:Self.decoderFailed(soundError),stalled:audio?.failed == false) else {
                        throw Failure("无法准备所选分 P 的音轨")
                    }
                    routes.retire(url,audio:true)
                }
                if (dropPicture && pictures.count > 1) || (dropAudio && sounds.count > 1) {
                    let label = dropPicture && dropAudio ? "音视频" : (dropPicture ? "视频" : "音频")
                    showFeedback(.message("正在为新分 P 切换" + label + "线路","arrow.triangle.2.circlepath"))
                }
                continue
            }
            switch plan.step(elapsed:elapsed - began,videoReady:v,audioReady:a,
                             failed:picture.failed || audio?.failed == true) {
            case .wait:
                checked = nil
                try await Task.sleep(for:.milliseconds(60))
            case .failed:throw Failure("所选分 P 的音视频未能载入或解码")
            case .expired:throw Failure("所选分 P 的音视频准备超时")
            case .ready:
                // Re-enter after the service hop and re-read the route, clock,
                // account, media identity and both players before detaching.
                if checked != plan {
                    guard await Service.shared.playbackRevision == revision else { throw CancellationError() }
                    checked = plan
                    continue
                }
                guard let main = picture.take() else { throw Failure("所选分 P 的画面准备失败") }
                let sound = audio?.take()
                guard plan.audio == nil || sound != nil else { throw Failure("所选分 P 的声音准备失败") }
                return (PartItems(plan:plan,routes:routes,path:probe,preparedPath:path,profile:routeAudio.route,
                                  picture:main,audio:sound),network,streams)
            }
        }
        throw CancellationError()
    }
    private func preparePart(_ input:Media,library:Library,cid:Int,jump:Int?,forced:Bool?,online:Bool,
                             afterEnd:Bool = false) -> Bool {
        guard let origin = partOrigin,input.bv == origin.bv,input.episode == 0,
              let detail = videoDetailSnapshot,detail.media.bv == origin.bv else { return false }
        let page = detail.parts.first { $0.id == cid }
        switch VideoPartSwitchPolicy.action(cid,for:origin,known:page != nil,pending:partSelection,
                                           jump:jump,forced:forced) {
        case .unavailable:return false
        case .keep:return true
        case .cancel:cancelPartSelection(); return true
        case .prepare:break
        }
        var request = input
        request.cid = cid
        request.progress = 0
        request.viewedAt = 0
        guard let page,let target = try? detail.playbackSelection(request,requireExact:true).item,
              target.cid == cid,target.bv == origin.bv,target.interactive != true,
              online || !library.stored.contains(where:{ $0.id == target.key }) else { return false }
        // Capture the outgoing CID before either the new playurl or its
        // cloud resume lookup can suspend. A failed switch keeps playing.
        if !afterEnd,hasPlayed,source?.bv == origin.bv,source?.cid == origin.cid {
            samplePosition()
            updateHeartbeat(flush:true)
            save()
        }
        // MiniPlayerManager.cancelSleepAfterCurrentForSwitch runs on the
        // accepted tap, before the playurl request. Waiting until installation
        // lets the outgoing end notification cancel this new selection.
        if let sleepTarget,!sleepTarget.keeps(target) {
            installSleepTimer(sleepClock,target:nil)
        }
        cancelPartSelection()
        selectionChanged()
        choosingCDN = nil
        cancelTierRequest()
        cancelUpgrade()
        cancelLanguageRequest()
        automaticVideo?.interrupt()
        let prepared = online ? nil : continuationForStart(input,part:cid)
        cancelPreheat()
        // Capture the committed codec at the tap as well. A pending
        // first-frame callback on the outgoing CID can still arrive later.
        let inherited = partQuality(input,cid:cid,library:library)
        let partCodecs = previousCodecs ?? codecs
        let voice = inherited?.language ?? ""
        let defaults = UserDefaults.standard
        let preference = partCodecs.preference(.playback(defaults))
        let play = trackChangePlayIntent
        let completed = afterEnd || (duration > 0 && clock >= duration && !play)
        let selected = VideoPartSwitchPolicy.Selection(origin:origin,cid:cid,play:forced ?? play,
            command:castReturnIntent,initiallyRunning:play,jump:jump,backward:nearbyBackward,
            completedAt:completed ? castReturnIntent : nil)
        let remote = origin.scope.shouldRead(item:target,
            remember:defaults.object(forKey:"remember") as? Bool ?? true,
            privateMode:defaults.bool(forKey:"privateMode"),
            enabled:defaults.object(forKey:"cloudResume") as? Bool != false,jump:jump,watchLater:watchLater)
        let fields = ["bvid":target.bv,"cid":String(cid)]
        partSelection = selected
        failedPart = nil
        resumeNotices = PlaybackResumeNoticePolicy()
        showFeedback(.message("正在载入 P\(page.number)","hourglass"))
        partSelectionWork = Task { @MainActor [weak self,weak library] in
            defer {
                if let self,self.partSelection?.id == selected.id {
                    self.partSelection = nil
                    self.partSelectionWork = nil
                    self.resumeOutgoingFailure()
                }
            }
            guard let self,let library else { return }
            func owns() -> Bool {
                !Task.isCancelled && selected.current(self.partSelection,at:self.partOrigin) &&
                    self.library === library && self.videoDetailSnapshot?.media.bv == target.bv &&
                    self.parts.contains { $0.id == cid }
            }
            let probe = NWPathMonitor()
            var transferred = false
            defer { if !transferred { probe.cancel() } }
            let began = ProcessInfo.processInfo.systemUptime
            let initial = await self.startupNetwork(probe)
            var revision = await Service.shared.playbackRevision
            guard owns() else { return }
            var refresh = VideoPartSwitchPolicy.Refresh(selected,began:began)
            @MainActor func read(_ revision:Int,reuse:Bool) async throws -> (PartItems,PlaybackQualityMode.Connection,Streams,Wire?) {
                let normal = initial.initial(defaults,portrait:false,video:true)
                let mode = inherited?.effectiveRequest(saving:normal.saving) ?? normal
                let useHistory = remote && !defaults.bool(forKey:"privateMode") &&
                    defaults.object(forKey:"remember") as? Bool != false && defaults.object(forKey:"cloudResume") as? Bool != false
                self.partStage(.manifest,for:selected)
                async let history:Wire? = useHistory ? Self.partHistory(fields,scope:origin.scope) : nil
                let result:Streams
                let fetchedQuality:Int
                let key = NextContinuation.Key(scope:origin.scope,source:prepared?.key.source ?? "",
                    target:target.key,quality:mode.key,preference:preference,speed:self.rate,
                    saving:mode.saving,continuingPart:mode.continuingPart)
                if reuse,let prepared,prepared.part == target.key,voice.isEmpty,initial.canReusePreheat,
                   Self.canPreheat(probe.currentPath),
                   self.source?.key == prepared.key.source,!defaults.bool(forKey:"privateMode"),
                   prepared.key.reusable(for:key,revision:prepared.revision,currentRevision:revision,
                                         created:prepared.created,now:ProcessInfo.processInfo.systemUptime) {
                    result = prepared.streams
                    fetchedQuality = mode.discoveryQuality
                } else {
                    let response = try await self.preparePartManifest(target,probe:probe,selected:selected,
                        inherited:inherited,voice:voice,preference:preference,revision:revision,began:began)
                    result = response.0
                    fetchedQuality = response.1
                }
                guard owns() else { throw CancellationError() }
                if useHistory { self.partStage(.history,for:selected) }
                let historyResult = await history
                guard await Service.shared.playbackRevision == revision,owns() else { throw CancellationError() }
                let progress = !defaults.bool(forKey:"privateMode") && defaults.object(forKey:"remember") as? Bool != false &&
                    defaults.object(forKey:"cloudResume") as? Bool != false ? historyResult : nil
                guard let available = result.compatible(with:VideoCodec.available.subtracting(partCodecs.failed)) else {
                    throw Failure("所选分 P 没有可用的画质或编码")
                }
                let (items,network,preparedStreams) = try await self.preparePartItems(target,streams:available,progress:progress,
                    jump:jump,inherited:inherited,library:library,probe:probe,initialQuality:fetchedQuality,
                    codecs:partCodecs,selected:selected,revision:revision)
                return (items,network,preparedStreams,progress)
            }
            do {
                let preparedOutput:(PartItems,PlaybackQualityMode.Connection,Streams,Wire?)
                do {
                    preparedOutput = try await read(revision,reuse:true)
                } catch {
                    guard owns(),error is CancellationError || (error as? URLError)?.code == .cancelled else { throw error }
                    let current = await Service.shared.refreshedPlaybackRevision(origin.scope,after:revision)
                    guard owns() else { return }
                    guard let current,refresh.consume(self.partSelection,origin:self.partOrigin,scope:library.historyScope,
                              user:library.account?.id,previous:revision,current:current,
                              now:ProcessInfo.processInfo.systemUptime) else { throw Failure("获取分 P 播放地址中断，请重试") }
                    // The preheated URLs belonged to the previous service
                    // revision. Retain only the user's CID and live intent.
                    revision = current
                    self.partStage(.reconnect,for:selected)
                    preparedOutput = try await read(current,reuse:false)
                }
                let (items,network,preparedStreams,progress) = preparedOutput
                guard owns(),let latest = self.partSelection,!self.expireSleepTimer() else { return }
                // Keep the old player alive if the final hop to this actor
                // outlived either signed URL, output route or network path.
                let lastPath = items.path.currentPath
                guard lastPath.status == .satisfied,lastPath == items.preparedPath else {
                    throw Failure("切换分 P 时网络已变化，请重试")
                }
                guard items.profile == Self.policyForOutput(AVAudioSession.sharedInstance()),
                      items.plan.canCommit(output:self.trackOutput,speed:self.rate,offset:self.syncOffset,
                                           now:Date.now.timeIntervalSince1970),
                      items.picture.status != .failed,items.audio?.status != .failed else {
                    throw Failure("切换分 P 时音视频或输出设备已变化，请重试")
                }
                guard let current = self.parts.first(where:{ $0.id == cid }),current.number == page.number,
                      self.videoDetailSnapshot?.parts == detail.parts,
                      VideoPartSwitchPolicy.fits(jump,duration:Double(current.duration)) else {
                    throw Failure("分 P 列表或时长已变化，请重新选择")
                }
                let resolved = PreparedPart(items:items,detail:detail,item:target,streams:preparedStreams,revision:revision,
                    scope:origin.scope,network:network,codecs:partCodecs,inherited:inherited,history:progress,
                    previous:self.partCheckpoint(before:target,revision:revision),returning:nil,backward:latest.backward)
                let autoplay = latest.autoplay(command:self.castReturnIntent,running:self.trackChangePlayIntent)
                self.partSelection = nil
                self.partSelectionWork = nil
                transferred = true
                self.beginPlayback(input,library:library,jump:jump,part:cid,continuing:true,
                    forcedPlay:autoplay,online:online,selectedEpisode:true,preparedPart:resolved)
            } catch {
                guard owns() else { return }
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                let reason:Error = cancelled ? Failure("重新获取播放地址中断，请重试") : error
                let status = (reason as? Failure)?.code ?? 0
                if SourceRecovery.classify(status:status,error:reason as NSError) != .denied,
                   VideoPartSwitchPolicy.Opening.permitsReturn(videoStatus:status,audioStatus:0),
                   status >= 0,self.outgoingFailure == nil {
                    self.failedPart = .init(origin:origin,target:cid,number:page.number,jump:jump,
                                            afterOpening:false,preparation:selected.id)
                }
                self.notice = "未切换到 P\(page.number)，已保留当前分 P。\(reason.localizedDescription)"
            }
        }
        return true
    }

    // Snapshot the real player on a committed navigation, not the last
    // periodic UI refresh. While a seek is pending its requested clock wins.
    var portraitTransferTime:Double {
        guard ready,!live,error == nil,player.status != .failed else { return clock }
        return PlayerRestart.sample(player.currentTime().seconds,
            playable:player.currentItem?.status == .readyToPlay,seeking:pendingSeek != nil) ?? clock
    }
    func start(_ input:Media,library:Library,audioOnly:Bool = false,jump:Int? = nil,part:Int? = nil,
               continuing:Bool = false,forcedPlay:Bool? = nil,online:Bool = false,cacheOnly:Bool = false,
               selectedEpisode:Bool = false,portraitCursor:PortraitMainPlayerSyncPolicy.Cursor? = nil) {
        if let cursor = portraitCursor,!audioOnly,jump == nil,
           cursor.matches(input,part:part,scope:library.historyScope) {
            // Keep a non-nil jump (including zero) to suppress history and
            // pass the precise value only through this load's resolve task.
            beginPlayback(input,library:library,jump:cursor.jump,part:part,continuing:continuing,
                          forcedPlay:forcedPlay,online:online,cacheOnly:cacheOnly,selectedEpisode:selectedEpisode,
                          portraitCursor:cursor)
            return
        }
        if continuing,selectedEpisode,!audioOnly,!cacheOnly,let part,
           jump == nil || source?.cid != part,preparePart(input,library:library,cid:part,jump:jump,forced:forcedPlay,online:online) { return }
        beginPlayback(input,library:library,audioOnly:audioOnly,jump:jump,part:part,continuing:continuing,
                      forcedPlay:forcedPlay,online:online,cacheOnly:cacheOnly,selectedEpisode:selectedEpisode)
    }
    private func beginPlayback(_ input:Media,library:Library,audioOnly:Bool = false,jump:Int? = nil,
                               part:Int? = nil,continuing:Bool = false,forcedPlay:Bool? = nil,
                               online:Bool = false,cacheOnly:Bool = false,selectedEpisode:Bool = false,
                               preparedPart:PreparedPart? = nil,
                               portraitCursor:PortraitMainPlayerSyncPolicy.Cursor? = nil,reloadPosition:Double? = nil,
                               retry:PlayerRestart.Retry? = nil) {
        if let retry {
            guard retry.matches(input,scope:library.historyScope),part == retry.cid else { return }
        }
        // Read the currently audible owner's state before closing a mini
        // player or handing off between video and the listening queue.
        let outgoing = library.activeVideo ?? library.listener
        let suppressed = interruption.active || (outgoing.source != nil && outgoing.interruption.active)
        // A recommendation already received by the prior owner will not
        // arrive again. Suppress this initial start without inheriting a
        // permanent interruption or the other player's delayed permission.
        let waitingForRoute = audioHandoff?.authorizedAt != nil || outgoing.audioHandoff?.authorizedAt != nil
        // A prepared part takes over the current session's controls. Read
        // Pause before resetPlayback releases the old MediaPlayer inbox.
        let pausedBeforeHandoff = (preparedPart != nil || retry != nil) && queuedAudioPause
        if let old = library.mini,old.engine !== self { library.closeMini(old) }
        if let active = library.pictureOwner?.delegate.engine,active !== self { active.stop() }
        if let other = library.activeVideo,other !== self { other.giveWay() }
        if !audioOnly { library.listener.pause() }
        library.activeVideo = audioOnly ? nil : self
        let sameScope = historyScope == library.historyScope
        // Capture the committed source before resetPlayback destroys the old
        // ledger. The next resolve owns this immutable snapshot exclusively.
        let inherited:AdaptiveVideoPolicy.Part?
        if let retry {
            inherited = retry.inherited
        } else if let preparedPart {
            // Even a nil preference is a decision made at the tap. Never
            // read a later quality commit off the outgoing AVPlayerItem.
            inherited = preparedPart.inherited
        } else {
            inherited = continuing && !audioOnly && !cacheOnly ?
                partQuality(input,cid:part,library:library) : nil
        }
        let retainedClock = sameScope ? sleepClock : nil
        let stopAtEnd = sameScope ? sleepTarget : nil
        library.sleepFinished = nil
        let partOrigin = continuing && part != nil && canShowDrawer && source?.bv == input.bv
            && source?.key == library.videoQueue.selected ? source?.key : nil
        let replace = error != nil || player.status == .failed || sound.status == .failed ||
            player.currentItem?.status == .failed || sound.currentItem?.status == .failed
        // Replacing the episode must not dismantle a detached PiP host.
        // Only the same AVPlayer and account may keep the AVKit session.
        let keepPicture = continuing && !audioOnly && !replace && inPictureInPicture &&
            !requestingPicture && restoringID == nil && validPictureOwner &&
            input.interactive != true && display?.player === player &&
            (library.pictureOwner?.controller === display || retainedPictureDetail != nil || retainedPictureMini != nil)
        if historyScope != library.historyScope || audioOnly { backgroundChoices.clear() }
        if !portraitPager || !sameScope || audioOnly || cacheOnly { stopPortraitWindow() }
        let warmNext:WarmContinuation?
        if preparedPart != nil { warmNext = nil }
        else if portraitPager && !audioOnly && !online && !cacheOnly {
            warmNext = claimPortrait(input,part:part)
        } else {
            warmNext = continuing && !audioOnly && !online && !cacheOnly ? continuationForStart(input,part:part) : nil
        }
        let keepReceiver = continuing && sameScope && !keepPicture && !cacheOnly && !audioOnly &&
            input.kind == .video && input.interactive != true && input.episodeRestriction == nil &&
            dlna.active && !dlna.busy && castState != nil && castState?.context == castContext &&
            library.privacy.locked == false
        // Adopt the cursor only when the new item actually takes over. A
        // cancelled part preparation must not consume a shuffle candidate.
        if var order = nearbyOrder {
            var next = input
            if let part { next.cid = part }
            if continuing,sameScope,!audioOnly,!cacheOnly,!portraitPager,
               !library.privacy.locked,!UserDefaults.standard.bool(forKey:"privateMode"),
               order.select(next,entries:playlist,scope:library.historyScope,back:preparedPart?.backward ?? nearbyBackward) {
                nearbyOrder = order
            } else { discardNearbyOrder() }
        }
        var reload:PartReload?
        if let position = reloadPosition,position.isFinite,let jump,jump > 0,
           position >= Double(jump),position < Double(jump)+1,
           !audioOnly,!self.audioOnly,!live,!storySwitching,previewOwner == nil,
           input.kind == .video,input.episode == 0,input.interactive != true,
           let target = draftTarget,target.bv == input.bv,target.cid == part,target.cid == input.cid,
           let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
           !library.privacy.locked,!library.showLogin,!UserDefaults.standard.bool(forKey:"privateMode") {
            reload = currentPartReload(input) ?? PartReload(target:target,scope:scope,position:position,
                loop:abLoop,cursor:sponsorCursor.forReload(target))
            if !sponsorConfig.enabled || sponsorConfig != SponsorBlock.config() { reload?.cursor = SponsorCursor() }
        }
        let reusingSurface = sameScope && !audioOnly && !self.audioOnly && !live && input.kind != .live &&
            source != nil && !keepPicture && !keepReceiver && display != nil
        let keepDecoderBlock = sameScope && owner == library.account?.id && continuing && ordinaryLoad &&
            !audioOnly && !cacheOnly && input.kind == .video && input.episode == 0 &&
            input.interactive != true && source?.interactive != true &&
            !library.privacy.locked && !library.showLogin
        let continuedCodecs = keepDecoderBlock ? codecs.nextLoad() : VideoCodecSession()
        let retainedChoice = retry == nil ? nil : partRecoveryChoices
        resetPlayback(keepingPicture:keepPicture,keepingReceiver:keepReceiver)
        interruptedReturn = retainedChoice?.renewing(visit:iteration)
        waitingForSwitchFrame = reusingSurface
        pendingPartReload = reload
        retryPoint = retry
        if let reload { requestedTime = reload.position }
        missingMedia.resetStalls()
        codecs = preparedPart?.codecs ?? continuedCodecs
        interruption = .replacement(interrupted:suppressed)
        displacedIntent = nil
        if replace { discardFailedPlayers() }
        self.library = library
        heartbeat = PlaybackHeartbeat()
        progressVisit = UUID()
        startedAt = Int(Date.now.timeIntervalSince1970)
        owner = library.account?.id
        historyScope = library.historyScope
        self.audioOnly = audioOnly
        inheritMute()
        if input.kind == .live { rate = 1 }
        else if !continuing { rate = RateChoices.preferred() }
        player.defaultRate = rate
        self.continuing = continuing
        onlineRequested = online
        original = input
        if audioOnly,library.listener === self { library.consumeListenNext(input.key) }
        queueRevision = library.videoQueue.revision
        queuePartOrigin = partOrigin
        obsoleteQueuePart = nil
        previousQueueKey = nil
        var chosen = input
        if let part { chosen.cid = part; chosen.progress = 0; chosen.viewedAt = 0 }
        source = chosen
        library.startAudioBar(listenerID:audioOnly && library.listener === self ? iteration : nil)
        busy = true
        error = nil
        errorCode = 0
        stage = "start"
        installSleepTimer(retainedClock,target:stopAtEnd?.keeps(chosen) == true ? stopAtEnd : nil)
        requestedPlay = !keepReceiver && !interruption.active && !waitingForRoute && !pausedBeforeHandoff &&
            PlaybackStart.requested(forced:forcedPlay,live:input.kind == .live,
            continuing:continuing,audio:audioOnly,autoplay:UserDefaults.standard.object(forKey:"autoplay") as? Bool ?? true)
        automaticEntry = requestedPlay
        retryPoint?.play = requestedPlay
        // Pauses, another player taking over, and audio route notifications
        // can precede the first suspension in resolve, even for local files.
        observeOutput(AVAudioSession.sharedInstance())
        configureRemote()
        let token = iteration
        let loadScope = library.historyScope
        runner = Task { [weak self] in
            guard let self else { return }
            do {
                var refresh = PlaybackStart.ScopeRefresh(request:token,scope:loadScope)
                while true {
                    try Task.checkCancellation()
                    guard self.iteration == token else { return }
                    var revision:Int?
                    do {
                        try await self.resolve(chosen,jump:jump,explicitPart:part != nil,cacheOnly:cacheOnly,
                            selectedEpisode:selectedEpisode,warmNext:refresh.retried ? nil : warmNext,
                            inherited:inherited,preparedPart:preparedPart,portraitCursor:portraitCursor,
                            startedRead:{ revision = $0 })
                        break
                    } catch {
                        let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                        guard cancelled,!Task.isCancelled,token == self.iteration else { throw error }
                        guard let revision,!refresh.retried,!audioOnly,!cacheOnly,preparedPart == nil,
                              chosen.kind == .video,chosen.episode == 0,chosen.interactive != true,
                              self.stage == "view" || self.stage == "playurl" else {
                            throw Failure("取流已中断，请重试")
                        }
                        let latest = await Service.shared.refreshedPlaybackRevision(loadScope,after:revision)
                        try Task.checkCancellation()
                        let loading = self.busy && !self.ready && self.error == nil && !self.offline &&
                            self.historyScope == loadScope && self.source?.bv == chosen.bv &&
                            self.owner == library.account?.id && library.activeVideo === self &&
                            !library.privacy.locked && !library.showLogin && self.displacedIntent == nil
                        guard refresh.consume(request:self.iteration,scope:library.historyScope,user:library.account?.id,
                                              loading:loading,previous:revision,current:latest) else {
                            throw Failure("取流已中断，请重试")
                        }
                        // Keep the existing player, callbacks, exact link position,
                        // voice and quality. Play/Pause may have changed during
                        // either await. Only install() consumes requestedPlay.
                        self.stage = "start"
                    }
                }
                try Task.checkCancellation()
            } catch {
                if token == self.iteration && !Task.isCancelled {
                    if let saved = preparedPart?.returning,let failed = self.returningRetry,
                       let current = self.source,current.key == saved.item.key,self.library === library,
                       self.historyScope == loadScope,loadScope.accepts(library.historyScope,loggedIn:library.account?.id),
                       !library.privacy.locked,!library.showLogin,library.activeVideo === self {
                        self.retryPoint = PlayerRestart.Retry(item:current,scope:loadScope,quality:saved.track.id,
                            mode:saved.mode,language:saved.streams.language,position:saved.position,play:self.requestedPlay)
                        self.interruptedReturn = .init(scope:loadScope,visit:token,bv:current.bv,prior:current.cid,
                            target:failed.page.id,jump:failed.jump,parts:self.parts)
                    }
                    self.retryPoint?.play = self.requestedPlay && !self.queuedAudioPause && !self.sleepDeadlinePassed
                    let issue = self.ordinaryLoad ? PlaybackLoadIssue.load(error) : nil
                    let now = ProcessInfo.processInfo.systemUptime
                    var hold = error as? PlaybackCooldown.Hold
                    if hold == nil,issue?.countsFailure == true,preparedPart == nil,
                       self.stage == "view" || self.stage == "playurl",
                       chosen.bv.hasPrefix("BV"),chosen.bv == self.source?.bv,
                       loadScope.accepts(library.historyScope,loggedIn:library.account?.id),
                       !(error is CancellationError),(error as? URLError)?.code != .cancelled {
                        library.playbackCooldown.failed(chosen.bv,now:now)
                        hold = library.playbackCooldown.pending(chosen.bv,now:now)
                    }
                    let missingDub = self.interruptedReturn != nil && error is AdaptiveVideoPolicy.MissingVoice
                    self.error = missingDub ? "原分 P 的配音已不可用，可改用默认配音或重新选择分 P。" :
                        (hold?.errorDescription ?? issue?.message ?? error.localizedDescription)
                    self.loadIssue = issue
                    self.loadHold = hold
                    self.errorCode = error is PlaybackCooldown.Hold ? 0 : ((error as? Failure)?.code ?? (error as NSError).code)
                    if keepPicture {
                        self.player.replaceCurrentItem(with:nil)
                        if self.detachedPicture { self.stop(); return }
                        self.endPictureOwnership()
                    }
                }
            }
            if self.iteration == token {
                self.busy = false
                if let retry = self.returningRetry,let current = self.partOrigin {
                    self.failedPart = .init(origin:current,target:retry.page.id,number:retry.page.number,
                                            jump:retry.jump,afterOpening:true)
                }
                self.returningRetry = nil
                self.updateNowPlaying()
            }
        }
    }

    private func resolve(_ input: Media, jump: Int?, explicitPart: Bool,cacheOnly:Bool,selectedEpisode:Bool,
                         warmNext:WarmContinuation? = nil,inherited:AdaptiveVideoPolicy.Part? = nil,
                         preparedPart:PreparedPart? = nil,
                         portraitCursor:PortraitMainPlayerSyncPolicy.Cursor? = nil,
                         startedRead:(Int) -> Void) async throws {
        // Keep the same network probe across the old and new detail. A
        // second monitor can initially report no path and miss a handover.
        let partProbe = preparedPart?.items?.path
        defer { partProbe?.cancel() }
        guard let library else { return }
        #if DEBUG && targetEnvironment(simulator)
        if portraitPager,ProcessInfo.processInfo.arguments.contains("--story-check") {
            let main = try await portraitSample()
            try Task.checkCancellation()
            guard historyScope == library.historyScope,original?.key == input.key else { throw CancellationError() }
            offline = true
            stage = "offline"
            duration = 30
            install(video:SampleTransfer.file("player_portrait.mp4"),audio:SampleTransfer.file(SampleTransfer.audio),
                    jump:portraitCursor?.position(input,scope:library.historyScope,duration:duration) ?? Double(jump ?? 0),
                    autoplay:requestedPlay,prepared:main)
            return
        }
        #endif
        if cacheOnly {
            offline = true
            stage = "offline"
            guard input.kind != .live,!onlineRequested,historyScope == library.historyScope,
                  !library.privacy.locked,owner == library.account?.id,
                  library.stored.contains(where:{ $0.id == input.key }) else {
                throw Failure("缓存不可用或已锁定，请重新选择播放方式")
            }
        }
        if input.kind == .live {
            let defaults = UserDefaults.standard
            let savedQuality = defaults.integer(forKey:"liveQuality")
            let videoQuality = defaults.integer(forKey:"quality")
            let requested = savedQuality > 0 ? savedQuality : Live.defaultQuality(video: videoQuality > 0 ? videoQuality : 80)
            let reply = try await Service.shared.livePlayback(room:input.room,quality:requested)
            try Task.checkCancellation()
            let resolved = reply.playerDirectory()
            guard let pick = resolved.choose(preference:defaults.string(forKey:"liveLine")) else {
                throw Failure("该直播间未提供 HLS 播放地址")
            }
            liveBudget = LiveReloadBudget()
            selectLiveRoute(resolved,index:pick.candidate,url:pick.url)
            seedLiveProbes(resolved.candidates)
            guard let url = pick.play.secureURL else { throw Failure("直播播放地址无效") }
            install(video: url, audio: nil, jump: 0, autoplay: requestedPlay)
            return
        }
        let defaults = UserDefaults.standard
        audioRequest = TrackPreference.saved(defaults).audio
        routeAudio.start(audioRequest)
        let remember = defaults.object(forKey: "remember") as? Bool ?? true
        func installTime(_ resolved:Media,normal:Int) -> Double {
            if let retryPoint,retryPoint.matches(resolved,scope:library.historyScope) {
                return retryPoint.position(duration:duration)
            }
            if let reload = currentPartReload(resolved),normal > 0,
               normal == PlayerRestart.position(reload.position,duration:duration) {
                return reload.position
            }
            guard let portraitCursor else { return Double(normal) }
            // Do not reuse even the rounded jump if metadata resolved a
            // different subject or this account changed while we awaited it.
            return portraitCursor.position(resolved,scope:library.historyScope,duration:duration) ?? 0
        }
        func startPosition(_ resolved:Media) -> Int {
            if let jump {
                if input.cid > 0 { return RelatedReturn.seek(jump,from:input,to:resolved) }
                return jump
            }
            if watchLater && !explicitPart && historyScope?.separate != true {
                return WatchPlayback.position(input,resolved:resolved,remember:remember,privateMode:defaults.bool(forKey:"privateMode"))
            }
            guard remember,resolved.episode == 0 || !defaults.bool(forKey:"privateMode") else { return 0 }
            let saved = max(0,library.savedPosition(resolved))
            // Explicit prepared selections apply the end threshold once,
            // against the final duration from this part's media response.
            if explicitPart,preparedPart?.items == nil { return PlayerRestart.position(Double(saved),duration:Double(resolved.duration)) ?? 0 }
            return saved
        }
        if !onlineRequested,!library.privacy.locked,library.stored.contains(where:{ $0.id == input.key }) {
            offline = true
            stage = "offline"
            let rows = try await playableParts(input,library:library)
            guard !rows.isEmpty,let copy = library.stored.first(where:{ $0.id == input.key && $0.playableFiles }) else {
                throw Failure(CacheJob.canPlayOnline(input) ? "离线文件缺失或不完整，可保留缓存并改用在线播放" : "离线文件缺失或不完整，已保留原文件")
            }
            localCopy = copy
            if !audioOnly {
                chapters = copy.resources?.chapters ?? []
                subtitles.begin(copy.item,library:library,scope:historyScope)
                subtitles.prepare(copy.resources?.availableCaptions ?? [],preferred:"",saved:copy,muted:mutedByUser || volume == 0)
            }
            installParts(rows,current:copy.item,library:library)
            source = copy.item
            duration = Double(copy.item.duration)
            loadSponsorSegments(copy.item)
            let position = startPosition(copy.item)
            install(video:copy.video,audio:copy.audio,jump:installTime(copy.item,normal:position),autoplay:requestedPlay)
            return
        }
        guard !cacheOnly else { throw Failure("缓存不可用，请重新选择播放方式") }
        // Keep this probe through the metadata, media and history awaits.
        // It belongs to one load only, including speculative part changes.
        let probe = audioOnly ? nil : (partProbe ?? NWPathMonitor())
        defer { if partProbe == nil { probe?.cancel() } }
        var network = PlaybackQualityMode.Connection.unknown
        if let preparedPart {
            guard preparedPart.item.key == input.key,preparedPart.item.bv == input.bv,
                  preparedPart.item.cid == input.cid,preparedPart.scope == library.historyScope,
                  historyScope == preparedPart.scope,!library.privacy.locked else { throw CancellationError() }
            network = preparedPart.network
            if partProbe == nil { probe?.start(queue:DispatchQueue.global(qos:.utility)) }
        } else if let probe {
            network = await startupNetwork(probe)
            try Task.checkCancellation()
        }
        let normal = network.initial(defaults,portrait:portraitPager,video:!audioOnly)
        let provisional = inherited?.effectiveRequest(saving:normal.saving) ?? normal
        let inheritedVoice = inherited?.language ?? ""
        // VideoPlaybackUseCase starts both calls when the feed already supplied a CID.
        // Do not install a speculative stream before the server confirms the selected part.
        let early = input.episode == 0 && input.cid > 0 && input.bv.hasPrefix("BV")
        let discover = !audioOnly && input.episode == 0 && input.bv.hasPrefix("BV")
        let firstQuality = discover ? provisional.discoveryQuality : provisional.request
        let preference = codecs.preference(.playback(defaults))
        let revision = await Service.shared.playbackRevision
        try Task.checkCancellation()
        startedRead(revision)
        var preparedNext:WarmContinuation?
        if let value = warmNext,let historyScope,discover,inheritedVoice.isEmpty,!library.privacy.locked,
           network.canReusePreheat || (portraitPager && network.cellular && !network.constrained &&
               defaults.bool(forKey:"portraitMobileMetadata") && value.video == nil && value.audio == nil),
           (portraitPager || defaults.bool(forKey:"prefetchVideo")),!defaults.bool(forKey:"privateMode"),
           !ProcessInfo.processInfo.isLowPowerModeEnabled,historyScope.accepts(library.historyScope,loggedIn:library.account?.id) {
            let criteria = NextContinuation.Key(scope:historyScope,source:value.key.source,target:input.key,
                quality:provisional.key,preference:preference,speed:rate,saving:provisional.saving,
                continuingPart:provisional.continuingPart)
            if value.key.reusable(for:criteria,revision:value.revision,currentRevision:revision,created:value.created,
                                  now:ProcessInfo.processInfo.systemUptime) { preparedNext = value }
        }
        guard preparedPart == nil || preparedPart?.revision == revision else {
            throw Failure("播放配置已变化，请重新选集")
        }
        if discover,preparedPart == nil,preparedNext == nil {
            guard let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id) else {
                throw CancellationError()
            }
            if let hold = library.playbackCooldown.pending(input.bv,now:ProcessInfo.processInfo.systemUptime) {
                throw hold
            }
        }
        let needsInitial = early && preparedNext == nil && preparedPart == nil
        let retryScope = retryPoint?.scope
        async let initial:Streams? = needsInitial ? Self.partStreams(input,quality:firstQuality,language:inheritedVoice,
            preference:preference,discovering:discover,revision:revision,scope:retryScope) : nil
        var item = input
        if item.episode == 0 {
            stage = "view"
            let detail:VideoMetadata
            if let preparedPart { detail = preparedPart.detail }
            else if let preparedNext { detail = preparedNext.detail }
            else { detail = try await Service.shared.videoDetail(input.bv) }
            try Task.checkCancellation()
            videoDetailSnapshot = detail
            parts = detail.parts
            episodeGuide = detail.guide
            let exact = EpisodeGuide.exactPart(online:onlineRequested,portrait:portraitPager,explicit:explicitPart,selected:selectedEpisode)
            let selection = try detail.playbackSelection(input,requireExact:exact)
            let full = selection.item
            if let retryPoint,!retryPoint.matches(full,scope:library.historyScope) {
                throw Failure("要重试的分 P 已变化，请重新选集")
            }
            obsoleteQueuePart = selection.obsolete
            if remember && !watchLater && !explicitPart && jump == nil {
                var sources = parts.map { ResumeSource(bvid: full.bv, cid: $0.id, label: $0.title) }
                var lookup: [String: Media] = [:]
                for part in parts {
                    var row = full
                    row.cid = part.id
                    row.duration = part.duration
                    if row.cid != full.cid { row.progress = 0; row.viewedAt = 0 }
                    lookup[full.bv + "#" + String(part.id)] = row
                }
                for group in episodeGuide.groups where group.id >= 0 {
                    for row in group.rows where row.item.cid > 0 && !row.item.bv.isEmpty {
                        lookup[row.item.bv + "#" + String(row.item.cid)] = row.item
                        sources.append(ResumeSource(bvid: row.item.bv, cid: row.item.cid,
                                                    label: ResumePlayback.seasonLabel(number: row.number, title: row.title)))
                    }
                }
                resumeSuggestion = ResumePlayback.suggestion(requestCid: input.cid,
                    firstCid: parts.first?.id ?? full.cid,
                    currentBvid: full.bv, currentCid: full.cid, sources: sources,
                    progress: { bvid, cid in
                        guard let row = lookup[bvid + "#" + String(cid)] else { return 0 }
                        return max(0,library.savedPosition(row)) * 1000
                    })
            }
            item = full
        }
        if item.episode > 0 { episodeGuide = EpisodeGuide.playlist(playlist) }
        source = item
        resolveNearbyParts(item)
        if let order = nearbyOrder,!order.owns(item,entries:playlist,scope:library.historyScope) {
            discardNearbyOrder()
        }
        guard item.cid > 0 else { throw Failure("分集编号不可用",playback:.missingCID) }
        guard let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id) else { throw CancellationError() }
        if !audioOnly { subtitles.begin(item,library:library,scope:scope) }
        let loadRemote = scope.shouldRead(item:item,remember:remember,privateMode:defaults.bool(forKey:"privateMode"),
            enabled:defaults.object(forKey:"cloudResume") as? Bool != false,jump:jump,watchLater:watchLater)
        let fields = ["bvid":item.bv,"cid":String(item.cid)]
        async let history:Wire? = loadRemote && preparedPart == nil ?
            (try? Service.shared.historyCall(.progress,fields,scope:scope)) : nil
        postLoad = PlaybackPostLoad()
        stage = "playurl"
        // An obsolete part may have been replaced by metadata resolution.
        // Do not pass the old choice or speculative response to that item.
        let matchesInput = Streams.matchesInitial(input,item) && item.interactive != true
        func currentMode() -> PlaybackQualityMode {
            if let path = probe?.currentPath,path.status == .satisfied { network = Self.playbackConnection(path) }
            let latest = network.initial(defaults,portrait:portraitPager,video:!audioOnly)
            if matchesInput,let inherited { return inherited.effectiveRequest(saving:latest.saving) }
            return latest
        }
        let qualityMode = currentMode()
        let target = qualityMode.request
        var result:Streams
        if let preparedPart {
            guard matchesInput,preparedPart.item.key == item.key,preparedPart.item.cid == item.cid,
                  preparedPart.scope == scope else { throw CancellationError() }
            result = preparedPart.streams
        } else if let preparedNext,preparedNext.part == item.key,item.interactive != true,qualityMode == provisional {
            // The response is metadata. Only confirmedNext can hand off a
            // restricted Wi-Fi asset and it checks the current link again.
            result = preparedNext.streams
        } else if early,Streams.matchesInitial(input,item),matchesInput || inherited == nil,
                  let fetched = try await initial {
            result = fetched
        } else {
            let ordinary = discover && item.episode == 0
            result = try await Self.partStreams(item,quality:ordinary ? qualityMode.discoveryQuality : target,
                language:qualityMode.continuingPart ? inheritedVoice : "",preference:preference,
                discovering:ordinary,revision:revision,scope:retryScope)
        }
        try Task.checkCancellation()
        guard scope.accepts(library.historyScope,loggedIn:library.account?.id) else { throw CancellationError() }
        if discover,item.episode == 0 { library.playbackCooldown.success(item.bv) }
        let confirmed = item
        let returning = preparedPart?.returning
        if codecs.blocksAV1,discover,result.isDash {
            if let filtered = codecs.directory(result) {
                result = filtered
            } else {
                // Do not drop a selected voice or a prepared pair to get
                // another codec. Only a plain start can add a lower tier.
                guard preparedPart == nil,result.language.isEmpty,inheritedVoice.isEmpty,
                      let usable = try await result.resolvingCodec(VideoCodec.available.subtracting([.av1]),fetch:{ qn in
                          try await Service.shared.supplement(for:confirmed,quality:qn,revision:revision,preference:preference)
                      }) else { throw Failure("本次会话无法解码 AV1，平台未提供其他可用编码") }
                result = usable
            }
        }
        let plan:Streams.Supplement = returning == nil && discover && item.episode == 0 && result.language.isEmpty ?
            result.supplement(target:target) : .none
        if case .beforeStart(let tier) = plan {
            let enriched = try await result.enriched(at:tier) { qn in
                try await Service.shared.supplement(for:confirmed,quality:qn,revision:revision,preference:preference)
            }
            if let usable = codecs.directory(enriched) { result = usable }
        }
        // Only a capability flag crosses to UI. Credentials stay in Service.
        var hasHD = false
        if !audioOnly,item.episode == 0,scope.primary > 0,library.account?.activeVIP == true {
            hasHD = await Service.shared.hasHDPlaybackAccess(scope:scope,revision:revision)
        }
        guard await Service.shared.playbackRevision == revision,!Task.isCancelled,
              scope.accepts(library.historyScope,loggedIn:library.account?.id) else { throw CancellationError() }
        hasHDPlaybackAccess = hasHD
        streams = result
        if case .background(let tier) = plan {
            updateTiers(result,quality:tier,item:item,scope:scope,revision:revision,preference:preference)
        }
        languages = item.episode == 0 ? result.languages : []
        let warmMode = currentMode()
        guard let track = returning?.track ?? Self.startupVideo(result,key:warmMode.key,saving:warmMode.saving,codecs:codecs) else {
            throw Failure("本次没有设备支持的画质，请在播放设置中选择其他画质后重试。")
        }
        audioRequest = returning?.request ?? routeRequest(result)
        routeAudio.handled()
        let choice = result.selection(audioRequest,rate:rate)
        quality = track.id
        duration = Double(result.duration > 0 ? result.duration : item.duration)
        loadSponsorSegments(item)
        loadPlayerExtensions(item)
        // Warm only the currently selected track while waiting for the
        // history account. A network change can still invalidate it.
        let warm = loadRemote && preparedPart == nil && !result.needsSound(choice,listen:audioOnly)
        if let prepared = preparedPart?.items {
            missingMedia = prepared.routes.attempted
            if prepared.routes.renewed { _ = recovery.renewExpired() }
        }
        missingMedia.begin(part:item.key,session:scope.session)
        let warmVideos = missingMedia.preferred(track.urls)
        let warmSounds = missingMedia.preferred(choice.sound?.track.urls ?? [],audio:true)
        let ranked = measuredRoutes(for:item,scope:scope,path:probe?.currentPath,track:track,sound:choice.sound,
                                     eligible:warmVideos,audio:warmSounds,wall:Date.now.timeIntervalSince1970)
        let warmVideo = ranked?.video.first ?? warmVideos.first ?? track.url
        let warmAudio = ranked?.audio.first ?? warmSounds.first
        let confirmedNext = preparedNext?.part == item.key && network.canReusePreheat &&
            preparedNext?.streams.response == result.response ? preparedNext : nil
        func preparedItem(_ asset:AVURLAsset?,_ url:URL?,_ buffered:AVPlayerItem?) -> AVPlayerItem? {
            guard let asset,let url,asset.playbackAddress == url else { return nil }
            if let buffered,buffered.asset === asset,buffered.status == .readyToPlay { return buffered }
            return AVPlayerItem(asset:asset)
        }
        if result.isDash {
            PlaybackMediaTransfer.shared.tracks(video:audioOnly ? 0 : track.bandwidth,audio:choice.sound?.track.bandwidth ?? 0)
        }
        let main = preparedItem(confirmedNext?.video,warmVideo,confirmedNext?.bufferedPicture) ??
            (warm ? asset(audioOnly ? (warmAudio ?? warmVideo) : warmVideo,voice:audioOnly && warmAudio != nil) : nil)
        let separate = preparedItem(confirmedNext?.audio,warmAudio,confirmedNext?.bufferedAudio) ??
            (warm && !audioOnly ? warmAudio.map { asset($0,voice:true) } : nil)
        let preload = [main,separate].compactMap { $0 }.map { item in
            Task { _ = try? await item.asset.load(.isPlayable) }
        }
        defer { for task in preload { task.cancel() } }
        let fetchedHistory = await history
        let response = loadRemote ? (preparedPart?.history ?? fetchedHistory) : nil
        if preparedPart == nil,loadRemote,await Service.shared.playbackRevision != revision {
            throw CancellationError()
        }
        if preparedPart?.items != nil {
            guard await Service.shared.playbackRevision == revision,library.activeVideo === self,
                  !library.privacy.locked,!library.showLogin,historyScope == scope,displacedIntent == nil else {
                throw Failure("播放会话已变化，请重新选集")
            }
        }
        try Task.checkCancellation()
        guard scope.accepts(library.historyScope,loggedIn:library.account?.id),source?.key == item.key else { throw CancellationError() }
        if let retryPoint {
            guard retryPoint.matches(item,scope:scope),library.activeVideo === self,
                  !library.privacy.locked,!library.showLogin,displacedIntent == nil else {
                throw Failure("播放会话已变化，请重新打开视频")
            }
        }
        var remote:Int?
        if let response,!defaults.bool(forKey:"privateMode"),defaults.object(forKey:"remember") as? Bool != false,
           defaults.object(forKey:"cloudResume") as? Bool != false {
            remote = HistoryScope.resumeSeconds(response,cid:item.cid)
            if !scope.separate && !audioOnly {
                preparedInfo = (item.key,response)
                vibrationFallback = OfficialVibration.Source.supplemental(response,bv:item.bv,cid:item.cid) ?? vibrationFallback
            }
        }
        let local = startPosition(item)
        let at = preparedPart?.items != nil ?
            VideoPartSwitchPolicy.startPosition(jump:jump,local:local,remote:remote,duration:duration) :
            HistoryScope.initialPosition(local:local,remote:remote,duration:duration)
        if let origin = resumeOrigin {
            let allowed = jump == nil && remember && !defaults.bool(forKey:"privateMode") &&
                defaults.object(forKey:"remember") as? Bool != false
            resumeNotices.begin(origin,saved:remote ?? local,start:at,requested:input.cid,
                maySuggestPart:loadRemote && !continuing,enabled:allowed)
            if let response { readLastPart(response,history:true) }
        }
        // Re-select from the already authorized response at the last
        // suspension point. Never open another URL request just for a path
        // change. Keep explicitly chosen tiers across parts.
        let finalMode = currentMode()
        let selected = finalMode == warmMode ? track :
            (Self.startupVideo(result,key:finalMode.key,saving:finalMode.saving,codecs:codecs) ?? track)
        let keepWarm = confirmedNext == nil || network.canReusePreheat
        // A manually prepared pair is all-or-nothing. Discovery, a route
        // change or a different resume decision may invalidate either item.
        var pair:PartItems?
        var partRoutes:(video:[URL],audio:[URL])?
        var finalChoice = choice
        if let part = preparedPart,let items = part.items {
            // History reads and the service hop can race an audio route,
            // preferred speed, network or calibration change. Resolve again
            // against the final manifest without reviving a failed file.
            let session = AVAudioSession.sharedInstance()
            if Self.policyForOutput(session) != routeAudio.route { updateRoute(session) }
            audioRequest = routeRequest(result)
            finalChoice = result.selection(audioRequest,rate:rate)
            routeAudio.handled()
            let wall = Date.now.timeIntervalSince1970
            var videos = items.routes.candidates(selected.urls,audio:false,now:wall)
            var sounds = items.routes.candidates(finalChoice.sound?.track.urls ?? [],audio:true,now:wall)
            if let priority = measuredRoutes(for:item,scope:scope,path:items.path.currentPath,track:selected,
                sound:finalChoice.sound,eligible:videos,audio:sounds,wall:wall) {
                videos = priority.video
                sounds = priority.audio
            }
            guard let video = videos.first,finalChoice.sound == nil || !sounds.isEmpty,
                  !result.isDash || result.sounds.isEmpty || finalChoice.sound != nil else {
                throw Failure("分 P 的可用音视频线路已变化，请重新选集")
            }
            guard VideoPartSwitchPolicy.Path.allows(selected.id,dash:result.isDash,policy:finalMode) else {
                throw Failure("当前网络要求省流画质，请重新选择分 P")
            }
            partRoutes = (videos,sounds)
            if part.streams.response == result.response,part.network == network,
               items.path.currentPath.status == .satisfied,items.path.currentPath == items.preparedPath,
               items.profile == routeAudio.route,
               items.plan.offset == syncOffset,items.plan.reusable(video:video,sound:sounds.first,at:at,speed:rate,now:wall),
               items.picture.status != .failed,items.audio?.status != .failed,
               (items.picture.asset as? AVURLAsset)?.playbackAddress == video,
               (items.audio?.asset as? AVURLAsset)?.playbackAddress == sounds.first {
                pair = items
            }
        }
        // History and capabilities crossed awaits since warming. Re-read
        // the network before handing a prepared AVPlayerItem to the player.
        if preparedPart == nil,chosenMirrors == nil {
            let videos = routeOrder(selected.urls,preferred:nil)
            let sounds = routeOrder(finalChoice.sound?.track.urls ?? [],preferred:nil,audio:true)
            partRoutes = measuredRoutes(for:item,scope:scope,path:probe?.currentPath,track:selected,sound:finalChoice.sound,
                eligible:videos,audio:sounds,wall:Date.now.timeIntervalSince1970)
        }
        let finalVideo = partRoutes?.video.first ?? routeOrder(selected.urls,preferred:chosenMirrors?.video).first
        let finalAudio = partRoutes?.audio.first ?? routeOrder(finalChoice.sound?.track.urls ?? [],
                                                                preferred:chosenMirrors?.audio,audio:true).first
        let preparedVideo = pair?.picture ?? (keepWarm && selected == track && warmVideo == finalVideo ? main : nil)
        let preparedSound = pair?.audio ?? (keepWarm && warmAudio == finalAudio ? separate : nil)
        if let video = confirmedNext?.video,preparedVideo?.asset === video { warmPicture = preparedVideo }
        if let audio = confirmedNext?.audio,preparedSound?.asset === audio { warmSound = preparedSound }
        if let saved = returning {
            let returning = try await returningPart(saved,scope:scope,library:library,probe:probe)
            let restored = returning.streams
            let restoredChoice = restored.selection(returning.request,rate:rate)
            guard !Task.isCancelled,source?.key == returning.item.key,library.activeVideo === self,
                  scope.accepts(library.historyScope,loggedIn:library.account?.id),!library.privacy.locked,!library.showLogin,
                  let routes = returning.routes.active(at:Date.now.timeIntervalSince1970),
                  let picture = routes.video.first,
                  restoredChoice.sound == returning.sound else {
                throw Failure("原分 P 的播放条件已经变化，请重新选集")
            }
            guard let path = probe?.currentPath,path.status == .satisfied else {
                throw Failure("暂时无法联网，请恢复网络后重试原分 P")
            }
            guard returning.allowsReturn(on:Self.playbackConnection(path),
                                         profile:Self.policyForOutput(AVAudioSession.sharedInstance())) else {
                throw Failure("省流设置或音频输出已变化，请重新打开原分 P")
            }
            missingMedia = returning.routes.retired
            missingMedia.begin(part:item.key,session:scope.session)
            streams = restored
            languages = restored.languages
            if restored.duration > 0 { duration = Double(restored.duration) }
            setVideoMode(returning.mode)
            quality = returning.track.id
            currentVideo = returning.track
            currentAudio = returning.sound
            videoHosts = routes.video
            audioHosts = routes.audio
            chosenMirrors = (picture,routes.audio.first)
            backupVariants = codecs.alternatives(restored,after:returning.track)
            audioHint = audioMessage(restoredChoice)
            if saved.streams.response != restored.response { notice = "已刷新原分 P 的音视频线路" }
            install(video:picture,audio:routes.audio.first,jump:returning.position,
                    autoplay:requestedPlay && !queuedAudioPause && !sleepDeadlinePassed)
            return
        }
        beginAutomaticVideo(finalMode,track:selected,streams:result,item:item,
            inherited:finalMode.continuingPart ? inherited?.mode : nil)
        install(track:selected,streams:result,jump:installTime(item,normal:at),autoplay:requestedPlay,selection:finalChoice,
                prepared:preparedVideo,preparedAudio:preparedSound,partRoutes:partRoutes)
        if let pair = logPair,result.isDash,item.kind == .video,item.episode == 0,item.interactive != true,
           item.episodeRestriction == nil,!audioOnly,!premiumCandidates(result).isEmpty,
           AdaptiveVideoPolicy.PremiumStart.eligible(initial:preparedPart == nil && inherited == nil,
               mode:finalMode,vip:library.account?.activeVIP == true,hdAccess:hasHD,link:network,
               quality:selected.id,selected:effectiveVideoMode.locked != nil) {
            premiumStart = PremiumStart(visit:iteration,pair:pair,response:result.response,output:trackOutput,
                revision:revision,scope:scope,voice:result.language)
        }
        // End-of-part and rapid follow-up selections may have no usable
        // checkpoint. Still defer the queue cursor and history until output.
        if let preparedPart,preparedPart.items != nil,ready,preparedPart.revision == revision,
           preparedPart.item.key == item.key,preparedPart.scope == scope {
            let guardID = VideoPartSwitchPolicy.Opening(scope:scope,visit:iteration,pair:failurePair,
                response:result.response,output:trackOutput,detail:seat.detail,bv:item.bv,cid:item.cid,
                seek:seekRevision,began:ProcessInfo.processInfo.systemUptime)
            awaitingPartOutput = true
            partOpening = PartOpening(guardID:guardID,previous:preparedPart.previous,
                                      detail:preparedPart.detail,jump:jump)
        }
        if qualityMode.continuingPart,!inheritedVoice.isEmpty,result.language != inheritedVoice {
            audioHint = retryScope == nil ? "此分 P 没有所选配音，已使用默认音轨。" : "原配音已不可用，已切回默认音轨。"
        }
        // Select the warning target from the requested preference, not
        // firstQuality. An optional lookup can still add an exact track.
        if !audioOnly,result.isDash,let warning = finalMode.warningTarget(actual:selected.id),
           !defaults.bool(forKey:"privateMode"),let pair = logPair {
            initialQualityCheck = (pair,result.response,warning,finalMode.limited)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private let delayedSample = DelayedSample()
    private var testingMedia:Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--recovery") || args.contains("--loopback")
    }
    @ObservationIgnored private var samplePort:UInt16?
    #endif
    private func asset(_ url: URL,voice:Bool = false) -> AVPlayerItem {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--loopback") {
            let files = ["missing.mp4","low.mp4","high.mp4","sound.m4a"]
            guard let samplePort,let file = files.first(where:{ url.absoluteString == SampleTransfer.origin + $0 }),
                  let local = URL(string:"http://127.0.0.1:\(samplePort)/\(file)") else {
                return AVPlayerItem(url:SampleTransfer.file("unknown-sample"))
            }
            return streamedItem(local)
        }
        if ProcessInfo.processInfo.arguments.contains("--recovery"),url.host == "fixture.invalid" {
            if url.lastPathComponent == SampleTransfer.video { return AVPlayerItem(url:SampleTransfer.file(SampleTransfer.video)) }
            if url.lastPathComponent == SampleTransfer.audio { return AVPlayerItem(url:SampleTransfer.file(SampleTransfer.audio)) }
            if url.lastPathComponent == SampleTransfer.lossless { return AVPlayerItem(url:SampleTransfer.file(SampleTransfer.lossless)) }
            return AVPlayerItem(url:SampleTransfer.file("unknown-sample"))
        }
        if url == DelayedSample.address && ProcessInfo.processInfo.arguments.contains("--recovery") {
            let sample = AVURLAsset(url:url)
            sample.resourceLoader.setDelegate(delayedSample,queue:.main)
            return AVPlayerItem(asset:sample)
        }
        #endif
        if url.isFileURL { return AVPlayerItem(url: url) }
        if !offline,!live,!compatible,!usingProjection,streams?.isDash == true,
           let scope = historyScope,scope == library?.historyScope,
           let media = PlaybackMediaTransfer.shared.asset(url,account:scope.session,voice:voice) {
            return AVPlayerItem(asset:media)
        }
        return streamedItem(url)
    }
    private func streamedItem(_ url:URL) -> AVPlayerItem {
        let options: [String:Any] = [
            AVURLAssetHTTPUserAgentKey: Service.ua,
            "AVURLAssetHTTPHeaderFieldsKey": ["Referer": Service.site]
        ]
        return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
    }

    // Reuse a manual mirror only through a URL supplied for the new track.
    // Never splice in a host or bring back an expired or retired URL.
    private func routeOrder(_ urls:[URL],preferred:URL?,audio:Bool = false) -> [URL] {
        let candidates = missingMedia.preferred(urls,audio:audio)
        guard let preferred,let host = preferred.host?.lowercased(),let source,let historyScope else { return candidates }
        let now = Date.now.timeIntervalSince1970,uptime = ProcessInfo.processInfo.systemUptime
        let eligible = candidates.filter {
            $0.host?.lowercased() == host && PlaybackCDN.allowed($0,now:now) &&
                !cdnHealth.cooling($0,item:source.key,session:historyScope.session,now:uptime)
        }
        guard let first = eligible.first(where:{ $0 == preferred }) ?? eligible.first else { return candidates }
        return [first] + candidates.filter { $0 != first }
    }
    private func continuingAudio(for track:Streams.Track,streams:Streams,choice:Streams.AudioChoice,
                                 eligible:[URL]) -> [URL]? {
        guard !usesEditedSource else { return nil }
        guard let change = qualitySwitch.pending,change.target == track,change.previous == currentVideo,
              ready,!busy,!audioOnly,!offline,!live,!compatible,!usingProjection,!changingLanguage,
              !storySwitching,!dlna.busy,!dlna.active,!player.isExternalPlaybackActive,
              !interruption.active,displacedIntent == nil,!inPictureInPicture,!requestingPicture,
              self.streams?.response == streams.response,streams.isDash,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id,
              audioSwitch.pending == nil,audioSeek == nil,pendingSeek == nil,
              audioHandoff == nil,reportedDenial == nil,error == nil,
              let item = sound.currentItem,item !== warmSound,item.status == .readyToPlay,
              sound.status == .readyToPlay,item.error == nil,sound.error == nil,
              let url = (item.asset as? AVURLAsset)?.playbackAddress else { return nil }
        return AdaptiveVideoPolicy.retainedSound(previous:currentAudio,selected:choice.sound,installed:url,
            active:audioHosts,eligible:eligible,now:Date.now.timeIntervalSince1970)
    }
    private func install(track:Streams.Track,streams:Streams,jump:Double,autoplay:Bool,
                         selection:Streams.AudioChoice? = nil,prepared:AVPlayerItem? = nil,preparedAudio:AVPlayerItem? = nil,
                         partRoutes:(video:[URL],audio:[URL])? = nil) {
        quality = track.id
        backupVariants = codecs.alternatives(streams,after:track)
        if let source,let historyScope { missingMedia.begin(part:source.key,session:historyScope.session) }
        videoHosts = partRoutes?.video ?? routeOrder(track.urls,preferred:chosenMirrors?.video)
        let choice = selection ?? streams.selection(audioRequest,rate:rate)
        let routes = partRoutes?.audio ?? routeOrder(choice.sound?.track.urls ?? [],preferred:chosenMirrors?.audio,audio:true)
        let retained = preparedAudio == nil ?
            continuingAudio(for:track,streams:streams,choice:choice,eligible:routes) : nil
        if retained == nil { audioRecovery = AudioRecovery() }
        currentVideo = track
        audioHint = audioMessage(choice)
        currentAudio = choice.sound
        audioHosts = retained ?? routes
        if streams.needsSound(choice,listen:audioOnly) {
            monitor?.cancel()
            discardFailedPlayers()
            pendingSeek = nil
            requestedTime = jump
            clock = jump
            requestedPlay = autoplay
            ready = false; buffering = false; playing = false
            recoveryHint = nil
            awaitingSound = !streams.sounds.isEmpty
            if awaitingSound {
                audioHint = rate > Pai.premiumAudioSpeed ? "暂无普通音轨，请调至 1.5 倍或以下，再选择音质" : "请选择平台提供的音质以继续播放"
            } else {
                audioHint = nil
                error = "此线路没有提供独立音轨，请重新获取或换一条视频"
            }
            return
        }
        install(video:videoHosts[0],audio:audioHosts.first,jump:jump,autoplay:autoplay,prepared:prepared,
                preparedAudio:preparedAudio,retainingSound:retained != nil)
    }

    private func audioMessage(_ choice:Streams.AudioChoice) -> String? {
        switch choice.reason {
        case .speed: return "超过 1.5 倍速，暂用普通音质"
        case .unavailable: return "所选音质不可用，已切换到 " + (choice.sound?.label ?? "普通音质")
        case .noTrack:
            guard streams?.isDash == true else { return nil }
            if audioOptions.isEmpty { return "此线路没有提供独立音轨，可能只有画面" }
            return "没有可用的普通音轨，请手动选择平台提供的音质或调整倍速"
        case nil: return nil
        }
    }

    private func monitorFailure(_ item:AVPlayerItem,audio:Bool) {
        let token = iteration
        let pair = failurePair
        let observer = NotificationCenter.default.addObserver(forName:AVPlayerItem.failedToPlayToEndTimeNotification,
                                                              object:item,queue:.main) { [weak self,weak item] event in
            let error = event.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            // Preserve a refusal from either item while the other item's
            // async error log is loading. Only mutate playback outside the notification.
            MainActor.assumeIsolated {
                guard let self,let item,self.iteration == token,self.failurePair == pair,
                      (audio ? self.sound : self.player).currentItem === item else { return }
                if SourceRecovery.classify(status:0,error:error) == .denied { self.reportedDenial = error }
            }
            Task { @MainActor in
                guard let self,let item,self.iteration == token,self.ready,self.failurePair == pair,
                      (audio ? self.sound : self.player).currentItem === item else { return }
                self.recover(video:!audio,sound:audio,error:error)
            }
        }
        failureTokens.append(observer)
    }

    @ObservationIgnored private var stereoTask:Task<Void,Never>?
    @ObservationIgnored private var stereoGeneration = UUID()
    @ObservationIgnored private var stereoTap:StereoTap?
    @ObservationIgnored private var stereoProcessor:MTAudioProcessingTap?
    @ObservationIgnored private weak var stereoItem:AVPlayerItem?
    @ObservationIgnored private var stereoMode = StereoPCM.Mode()
    @ObservationIgnored private var stereoStartup = StereoPCM.Startup()
    private(set) var stereoMessage = ""
    private func removeStereoTap() {
        stereoTask?.cancel()
        stereoTask = nil
        stereoGeneration = UUID()
        stereoStartup = StereoPCM.Startup()
        stereoTap?.disable()
        if let item = stereoItem,let tap = stereoProcessor,
           let params = item.audioMix?.inputParameters,params.count == 1,params.first?.audioTapProcessor === tap {
            item.audioMix = nil
        }
        stereoItem = nil
        stereoProcessor = nil
        stereoTap = nil
        stereoMode = StereoPCM.Mode()
        if !stereoMessage.isEmpty { stereoMessage = "" }
    }
    private var stereoAllowed:Bool {
        guard let library,ready,error == nil,ownsMute(library),!library.privacy.locked,
              !live,!usingProjection,!player.isExternalPlaybackActive else { return false }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && !outputs.contains { $0.portType == .airPlay || $0.portType == .HDMI }
    }
    func refreshStereo() {
        if let pending = gainRequest,pending.pair != failurePair || pending.route != outputRevision ||
            pending.previous != StereoPCM.Mode.read().amplification || !stereoAllowed { gainRequest = nil }
        let mode = requestedMode
        guard mode.enabled else {
            if stereoItem != nil || !stereoMessage.isEmpty { removeStereoTap() }
            return
        }
        guard stereoAllowed,let item = sound.currentItem ?? player.currentItem else {
            if stereoItem != nil { removeStereoTap() }
            if stereoMessage != "当前输出使用原声" { stereoMessage = "当前输出使用原声" }
            return
        }
        if item === stereoItem,mode == stereoMode {
            if let tap = stereoTap {
                let status = tap.status
                let output = item === sound.currentItem ? sound : player
                if stereoStartup.expired(status:status,time:item.currentTime().seconds,
                    playing:output.timeControlStatus == .playing && pendingSeek == nil && !interruption.active) {
                    // Leave this item in bypass until the user changes mode,
                    // the route changes, or the playback engine replaces it.
                    gainRequest = nil
                    blockedAmplification = item
                    removeStereoTap()
                    stereoItem = item
                    stereoMode = mode
                    stereoMessage = "当前音频格式使用原声"
                    return
                }
                if status == 1 {
                    blockedAmplification = nil
                    if let request = gainRequest,request.value == mode.amplification,
                       request.route == outputRevision,request.pair == failurePair,
                       request.previous == StereoPCM.Mode.read().amplification {
                        UserDefaults.standard.set(request.value,forKey:PlaybackSoundPreset.gainKey)
                        gainRequest = nil
                        outputRevision = UUID()
                    }
                }
                let message = status == 1 ? "已处理双声道音频" : "等待解码音频"
                if message != stereoMessage { stereoMessage = message }
            } else if stereoTask == nil {
                gainRequest = nil
                blockedAmplification = item
            }
            return
        }
        removeStereoTap()
        guard item.status == .readyToPlay else { return }
        stereoItem = item
        stereoMode = mode
        guard let asset = item.asset as? AVURLAsset,item.audioMix == nil,
              StereoPCM.allowed(asset.playbackAddress,live:live,external:usingProjection) else {
            stereoMessage = "当前媒体使用原声"
            return
        }
        stereoMessage = "正在检查音轨"
        let token = stereoGeneration,visit = iteration,pair = failurePair
        stereoTask = Task { @MainActor [weak self,weak item] in
            defer { if self?.stereoGeneration == token { self?.stereoTask = nil } }
            do {
                let restricted = try await asset.load(.hasProtectedContent)
                guard !restricted,!Task.isCancelled else { throw CancellationError() }
                let tracks = try await asset.loadTracks(withMediaType:.audio)
                guard let self,let item,!Task.isCancelled,self.stereoGeneration == token,
                      self.iteration == visit,self.failurePair == pair,self.stereoItem === item,
                      (self.sound.currentItem ?? self.player.currentItem) === item,
                      self.stereoAllowed,self.requestedMode == mode else { throw CancellationError() }
                guard tracks.count == 1,let track = tracks.first,item.audioMix == nil,
                      item.tracks.contains(where:{ $0.isEnabled && $0.assetTrack?.trackID == track.trackID }),
                      item.status == .readyToPlay else { self.stereoMessage = "当前音轨使用原声"; return }
                let processor = StereoTap(mode)
                guard let tap = processor.create() else { self.stereoMessage = "音频处理不可用，继续播放原声"; return }
                let input = AVMutableAudioMixInputParameters(track:track)
                input.audioTapProcessor = tap
                let mix = AVMutableAudioMix()
                mix.inputParameters = [input]
                self.stereoTap = processor
                self.stereoProcessor = tap
                self.stereoMessage = "等待解码音频"
                item.audioMix = mix
            } catch {
                guard let self,!Task.isCancelled,self.stereoGeneration == token else { return }
                self.stereoMessage = "无法处理此音轨，继续播放原声"
            }
        }
    }

    private func clearFailureObservers(retainingSound:Bool = false) {
        endParallelRead()
        refreshControl = nil
        deferredLoopEnd = nil
        outgoingFailure = nil
        pendingRateAudio = false
        partOpening = nil
        voiceReturn = nil
        confirmingLanguage = false
        liveRequest?.cancel()
        liveRequest = nil
        liveTicket = nil
        probeTicket = nil
        probingLive = false
        cancelLanguageRequest()
        cancelPartSelection()
        cancelTierRequest()
        cancelUpgrade()
        // An in-flight tap belongs to the prior pair. A completed tap on the
        // still attached item can keep its decoder and gain state.
        if !retainingSound || stereoTask != nil || stereoItem !== sound.currentItem { removeStereoTap() }
        for token in failureTokens { NotificationCenter.default.removeObserver(token) }
        failureTokens.removeAll()
        discardPendingRemote(preservingPause:true)
        releaseBulletScrub()
        bulletJump = nil
        failurePair = UUID()
        automaticVideo?.transition = nil
        initialQualityCheck = nil
        qualityFailure = nil
        choosingCDN = nil
        cdnReceipt = nil
        reportedDenial = nil
    }

    private static func mediaStatus(_ item:AVPlayerItem?) async -> MissingMediaFiles.Report {
        guard let item else { return .init(code:0,uri:nil) }
        if let asset = item.asset as? AVURLAsset,asset.url.scheme == PlaybackMediaTransfer.scheme,
           let report = await PlaybackMediaTransfer.shared.failure(asset,failed:item.status == .failed) {
            return report
        }
        return await withCheckedContinuation { result in
            item.fetchErrorLog { log in
                let event = log?.events.last
                result.resume(returning:.init(code:event?.errorStatusCode ?? 0,uri:event?.uri))
            }
        }
    }

    // Both callers check the current item pair and platform refusals after
    // awaiting AVFoundation. Only the track that triggered this recovery counts.
    @discardableResult private func rememberMissing(main:MissingMediaFiles.Report?,separate:MissingMediaFiles.Report?) -> Bool {
        guard !offline,!live,!usingProjection,!storySwitching,storyPrompt == nil,
              let library,owner == library.account?.id,historyScope == library.historyScope else { return false }
        let forbidden = main?.code == 403 || separate?.code == 403
        if forbidden,!compatible,let media = source,streams != nil,
           SourceRecovery.expired(status:403,video:videoHosts.first,audio:audioHosts.first,
                                  nowMS:Int64(Date.now.timeIntervalSince1970*1000)) {
            // An expired signature is not a missing file, even after a
            // previous refresh. Do not cool down the CDN for that response.
            guard !library.privacy.locked,recovery.renewExpired() else { return false }
            refreshSource(media,expired:true)
            return true
        }
        missingMedia.record(main:main,separate:separate,video:videoHosts.first,audio:audioHosts.first,listen:audioOnly)
        if !audioOnly,let item = source?.key,let scope = historyScope {
            let now = ProcessInfo.processInfo.systemUptime
            if main != nil { cdnHealth.failed(videoHosts.first,item:item,session:scope.session,now:now) }
            if separate != nil { cdnHealth.failed(audioHosts.first,item:item,session:scope.session,now:now) }
        }
        return false
    }

    private func stopForRefusal(videoStatus:Int,audioStatus:Int) -> Bool {
        if let reportedDenial {
            handleFailure(video:true,sound:true,error:reportedDenial,status:0)
            return true
        }
        for (track,status) in [(player,videoStatus),(sound,audioStatus)] {
            let itemError = track.currentItem?.error as NSError?
            let engineError = track.error as NSError?
            let problem = SourceRecovery.classify(status:0,error:engineError) == .denied ? engineError : itemError
            if SourceRecovery.classify(status:status,error:problem) == .denied {
                handleFailure(video:track === player,sound:track === sound,error:problem,status:status)
                return true
            }
        }
        return false
    }

    private func recover(video:Bool,sound:Bool,error:NSError?) {
        guard ready,let main = player.currentItem,video || self.sound.currentItem != nil else { return }
        if let pending = partSelection,pending.current(partSelection,at:partOrigin),
           reportedDenial == nil,SourceRecovery.classify(status:0,error:error) != .denied {
            if var held = outgoingFailure {
                held.picture = held.picture || video
                held.sound = held.sound || sound
                if held.reason == nil { held.reason = error }
                outgoingFailure = held
            } else {
                outgoingFailure = .init(owner:.init(pending.origin),picture:video,sound:sound,reason:error)
                monitor?.cancel()
                if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
                finishToken = nil
                // Silence a still-running companion track. Play/Pause keep
                // changing requestedPlay while the replacement is loading.
                player.pause()
                self.sound.pause()
                vibration.pause()
                playing = false
                buffering = false
                updateNowPlaying()
            }
            return
        }
        outgoingFailure = nil
        if usesEditedSource { restoreEditedSource(failed:true); return }
        selectionChanged()
        cancelPreheat()
        let token = iteration
        let pair = failurePair
        let other = self.sound.currentItem
        monitor?.cancel()
        cancelLanguageRequest()
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        finishToken = nil
        ready = false; busy = true; playing = false; buffering = false
        player.pause(); self.sound.pause()
        Task { @MainActor [weak self] in
            let picture = await Self.mediaStatus(main)
            let secondary = await Self.mediaStatus(other)
            let revision = await Service.shared.playbackRevision
            let videoStatus = picture.code,audioStatus = secondary.code
            guard let self,self.iteration == token,self.failurePair == pair,self.busy,!self.ready,
                  self.player.currentItem === main,self.sound.currentItem === other else { return }
            self.busy = false
            guard !self.stopForRefusal(videoStatus:videoStatus,audioStatus:audioStatus) else { return }
            self.retainSwitchPosition()
            if SourceRecovery.classify(status:0,error:error) != .denied {
                if self.restorePreviousPart(revision:revision,picture:picture,secondary:secondary) { return }
                let local = SourceRecovery.localDecoder(Self.decoderFailed(error),
                    status:video ? videoStatus : audioStatus,error:error)
                if !local,self.rememberMissing(main:video ? picture : nil,separate:sound ? secondary : nil) { return }
                if self.restoreVoiceIfNeeded(video:video,soundFailed:sound,revision:revision,
                    videoStatus:videoStatus,audioStatus:audioStatus) { return }
            }
            self.retryPoint = self.retryForCurrentPart()
            self.clearFailureObservers()
            self.handleFailure(video:video,sound:sound,error:error,status:video ? videoStatus : audioStatus)
        }
    }
    private static func decoderFailed(_ error:NSError?) -> Bool {
        var cause = error
        for _ in 0..<5 {
            guard let current = cause else { break }
            if current.domain == AVFoundationErrorDomain,
               [AVError.Code.decoderNotFound,.decoderTemporarilyUnavailable,.decodeFailed].contains(where:{ $0.rawValue == current.code }) {
                return true
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
    private func recoverDecoder(_ error:NSError?) -> Bool {
        guard !offline,!live,!compatible,!audioOnly,let streams,streams.isDash,let currentVideo,let broken = currentCodec,
              Self.decoderFailed(error) else { return false }
        let families = codecs.replacements(streams,after:currentVideo,second:TrackPreference.saved().second,
                                            supported:VideoCodec.available)
        recordRecovery(.decoder)
        let failure = "无法解码 \(broken.title) 画面，当前画质没有可用的备选编码。请尝试兼容播放或更改编码设置"
        guard canReturnToLocalTrack,let source,!families.isEmpty else {
            finishRecovery(failure,code:error?.code ?? 0)
            return true
        }
        let plan = PlaybackReissue.Decoder(failed:currentVideo,families:families,original:streams)
        if installDecoder(plan,using:streams) { return true }
        // One fresh read per failed family. No retries for an entitlement
        // response, an interactive branch or a different episode.
        guard source.kind == .video,source.episode == 0,source.episodeRestriction == nil,
              source.interactive != true,source.cid > 0,source.bv.hasPrefix("BV"),
              !dlna.active,!requestingPicture,qualitySwitch.pending == nil,audioSwitch.pending == nil else {
            finishRecovery(failure,code:error?.code ?? 0)
            return true
        }
        refreshSource(source,returning:.decoder(plan))
        return true
    }
    private func installDecoder(_ plan:PlaybackReissue.Decoder,using response:Streams) -> Bool {
        guard canReturnToLocalTrack,currentVideo == plan.failed,let source,let scope = historyScope,
              let updated = codecs.directory(response),
              let broken = VideoCodec.family(plan.failed.codec),codecs.failed.contains(broken) else { return false }
        let wall = Date.now.timeIntervalSince1970
        let uptime = ProcessInfo.processInfo.systemUptime
        func eligible(_ url:URL,audio:Bool) -> Bool {
            #if DEBUG && targetEnvironment(simulator)
            if testingMedia,url.absoluteString.hasPrefix(SampleTransfer.origin) { return true }
            #endif
            return !missingMedia.remaining([url],audio:audio).isEmpty &&
                !cdnHealth.cooling(url,item:source.key,session:scope.session,now:uptime) &&
                !PlaybackReissue.routes([url],now:wall).isEmpty
        }
        guard let track = plan.track(in:updated,eligible:{ eligible($0,audio:false) }),
              let other = VideoCodec.family(track.codec),!codecs.failed.contains(other) else { return false }
        let video = routeOrder(track.urls,preferred:chosenMirrors?.video).filter { eligible($0,audio:false) }
        let choice = PlaybackReissue.sound(currentAudio,in:updated,request:audioRequest,rate:rate)
        let audio = routeOrder(choice.sound?.track.urls ?? [],preferred:chosenMirrors?.audio,audio:true)
            .filter { eligible($0,audio:true) }
        guard let url = video.first,choice.sound == nil || !audio.isEmpty,
              currentAudio == nil || choice.sound != nil else { return false }
        let resume = !expireSleepTimer() && requestedPlay && !interruption.active && !queuedAudioPause
        let at = requestedTime
        let keep = currentAudio == choice.sound && canKeepMirrorAudio(audio)
        codecs.choose(other)
        streams = updated
        if !updated.languages.isEmpty { languages = updated.languages }
        currentVideo = track
        quality = track.id
        currentAudio = choice.sound
        audioHint = audioMessage(choice)
        videoHosts = video
        audioHosts = audio
        backupVariants = codecs.alternatives(updated,after:track)
        busy = false
        discardFailedPlayers(retainingSound:keep)
        codecHint = "\(broken.title) 解码失败，改用 \(other.title)"
        recoveryHint = codecHint
        install(video:url,audio:audio.first,jump:at,autoplay:resume,retainingSound:keep)
        awaitCDNOutput("已改用 \(other.title)，播放已恢复",recovery:true)
        return true
    }
    // AVURLAsset keeps the Wi-Fi-only options used for background warming.
    // If the foreground route changes, retry that pair once with the standard
    // playback options, retaining both the user's pause and current position.
    private func reopenWarmPair(video:Bool,sound:Bool,status:Int,network:Bool) -> Bool {
        let restricted = (video && warmPicture != nil && warmPicture === player.currentItem) ||
            (sound && warmSound != nil && warmSound === self.sound.currentItem)
        guard NextContinuation.reopenRestricted(restricted:restricted,status:status,network:network,denied:reportedDenial != nil),
              let library,owner == library.account?.id,historyScope == library.historyScope,
              library.activeVideo === self,!library.privacy.locked,!interruption.active,displacedIntent == nil,
              !usingProjection,!offline,!audioOnly,!live,let selected = videoHosts.first else { return false }
        warmPicture = nil
        warmSound = nil
        let at = requestedTime,play = requestedPlay
        discardFailedPlayers()
        install(video:selected,audio:audioHosts.first,jump:at,autoplay:play)
        return true
    }
    private enum TrackReturn {
        case decoder(PlaybackReissue.Decoder)
        case quality(TrackSwitchGate<Streams.Track>.Pending,automatic:Bool,reason:QualitySwitchFailure.Reason)
        case audio(Streams.Track,stable:Streams.Sound?)
        case voice(VoiceReturn)
        var originalVoice:VoiceReturn? {
            if case .voice(let prior) = self { return prior }
            return nil
        }
        var picture:Streams.Track {
            switch self {
            case .decoder(let plan): return plan.failed
            case .quality(let change,_,_): return change.previous
            case .audio(let track,_): return track
            case .voice(let prior): return prior.video
            }
        }
        func selection(in streams:Streams,request:Int,rate:Float) -> Streams.AudioChoice {
            switch self {
            case .decoder: return streams.selection(request,rate:rate)
            case .audio(_,let stable): return PlaybackReissue.sound(stable,in:streams,request:request,rate:rate)
            case .quality: return streams.selection(request,rate:rate)
            case .voice(let prior):
                return PlaybackReissue.sound(prior.sound,in:streams,request:prior.previousRequest,rate:rate)
            }
        }
    }
    private var canReturnToLocalTrack:Bool {
        guard let library,let scope = historyScope,ownsMute(library),
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked,!library.showLogin,!offline,!live,!usingProjection,
              !dlna.busy,!dlna.active,!player.isExternalPlaybackActive,!storySwitching,
              storyPrompt == nil,!checkingMP4,!compatible else { return false }
        return true
    }
    private func reportReturn(_ previous:TrackReturn) {
        guard canReturnToLocalTrack,error == nil,!awaitingSound,quality == previous.picture.id else { return }
        switch previous {
        case .decoder:break
        case .audio: notice = "音轨切换失败，正在恢复之前的音质设置"
        case .voice:
            confirmingLanguage = true
            notice = "新配音无法播放，已重新获取原配音"
        case .quality(let change,let automatic,let reason):
            if automatic { notice = "自动调整画质失败，正在恢复原画质。" }
            else { reportQualityRollback(change,reason:reason) }
        }
    }
    private func returnToTrack(_ previous:TrackReturn,streams:Streams,keepPicture:Bool = false) {
        let track = previous.picture
        guard !stopForRefusal(videoStatus:0,audioStatus:0) else { return }
        guard canReturnToLocalTrack,let source,self.streams?.response == streams.response else {
            finishRecovery("播放会话已变化，请重新打开视频",code:0)
            return
        }
        let choice = previous.selection(in:streams,request:audioRequest,rate:rate)
        let picture = missingMedia.remaining(routeOrder(track.urls,preferred:chosenMirrors?.video),audio:false)
        let audio = missingMedia.remaining(routeOrder(choice.sound?.track.urls ?? [],
            preferred:chosenMirrors?.audio,audio:true),audio:true)
        let now = Date.now.timeIntervalSince1970
        // Only the new sound is opened. The video may already have passed
        // its signed deadline without any interruption of buffered output.
        if case .audio = previous,keepPicture,!audioOnly,track == currentVideo,
           let main = player.currentItem,main.status == .readyToPlay,player.status == .readyToPlay,
           main.error == nil,player.error == nil,pendingSeek == nil,
           let installed = (main.asset as? AVURLAsset)?.playbackAddress,videoHosts.first == installed,
           track.urls.contains(installed) {
            var sound = PlaybackReissue.routes(audio,now:now)
            #if DEBUG && targetEnvironment(simulator)
            if testingMedia,audio.allSatisfy({ $0.absoluteString.hasPrefix(SampleTransfer.origin) }) {
                sound = audio
            }
            #endif
            if let url = sound.first {
                ready = true
                busy = false
                currentAudio = choice.sound
                audioHint = audioMessage(choice)
                audioHosts = sound
                audioRecovery = AudioRecovery()
                recoveryHint = nil
                error = nil
                replaceAudio(url,main:main)
                resumeAfterSoundReplacement()
                reportReturn(previous)
                return
            }
        }
        let required = choice.sound != nil || (streams.isDash && currentAudio != nil)
        var routes = PlaybackReissue.ReturnRoutes.resolve(video:picture,audio:audio,
            requiresAudio:required,now:now)
        #if DEBUG && targetEnvironment(simulator)
        if testingMedia,!picture.isEmpty,!required || !audio.isEmpty,
           (picture+audio).allSatisfy({ $0.absoluteString.hasPrefix(SampleTransfer.origin) }) {
            routes = .ready(video:picture,audio:audio)
        }
        #endif
        switch routes {
        case .ready(let video,let sound):
            recoveryHint = nil
            error = nil
            let resume = !expireSleepTimer() && requestedPlay && !interruption.active && !queuedAudioPause
            discardFailedPlayers()
            install(track:track,streams:streams,jump:requestedTime,autoplay:resume,
                    selection:choice,partRoutes:(video:video,audio:sound))
            reportReturn(previous)
        case .expired:
            guard streams.isDash,source.kind == .video,source.episode == 0,
                  source.episodeRestriction == nil,source.interactive != true,
                  recovery.renewExpired() else {
                finishRecovery("原音画线路已过期，请重新获取",code:0)
                return
            }
            refreshSource(source,expired:true,returning:previous)
        case .unavailable:
            finishRecovery("原音画线路暂时不可用，请重试",code:0)
        }
    }
    private func handleFailure(video:Bool,sound:Bool,error:NSError?,status:Int) {
        if usesEditedSource { restoreEditedSource(failed:true); return }
        // Refusals and identity changes must win over all automatic actions,
        // including a pending track rollback and a local timeout retry.
        let diagnosis = SourceRecovery.resolve(status:status,error:error)
        let fault = diagnosis.fault
        guard owner == library?.account?.id else {
            finishRecovery("账号已更换，请重新打开视频",code:0)
            return
        }
        guard fault != .denied else {
            let signIn = [NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication,401].contains(diagnosis.code)
            let issue:PlaybackLoadIssue = signIn ? .login : .response(diagnosis.code)
            finishRecovery(issue.message,code:diagnosis.code,issue:issue)
            return
        }
        if usingProjection { restoreLocalTracks(failed:true); return }
        let network = fault == .network || diagnosis.code == NSURLErrorDataNotAllowed ||
            (error?.domain == NSURLErrorDomain && error?.code == NSURLErrorDataNotAllowed)
        if reopenWarmPair(video:video,sound:sound,status:status,network:network) { return }
        if PlayerTimeoutRecovery.isLocalTimeout(error,status:status) {
            // Re-open only the selected pair, including after an earlier CDN switch.
            // Never let an unavailable or protected cache fall through to an online source.
            if offline {
                guard let library,!library.privacy.locked,historyScope == library.historyScope,let localCopy,
                      library.stored.contains(where:{ $0.id == localCopy.id && $0.separateAudio == localCopy.separateAudio }) else {
                    finishRecovery("缓存不可用或已锁定，请重新选择播放方式",code:0)
                    return
                }
            }
            let main = offline ? localCopy?.video : videoHosts.first
            let other = offline ? localCopy?.audio : audioHosts.first
            if !live,!storySwitching,let main,timeoutRecovery.consume(error,status:status) {
                let position = requestedTime
                let resume = requestedPlay && !interruption.active
                discardFailedPlayers()
                recoveryHint = "播放器响应超时，正在本地重试"
                recordRecovery(.timeout)
                install(video:main,audio:other,jump:position,autoplay:resume)
                awaitCDNOutput("重新打开线路，播放已恢复",recovery:true)
            } else {
                finishRecovery("播放器操作超时，请手动重试",code:error?.code ?? status)
                offlineRetry = offline && localCopy != nil
            }
            return
        }
        if sound || audioOnly {
            let current = AudioChoiceState(request:audioRequest,sound:currentAudio)
            if audioSwitch.pending?.target == current { manualSound = nil }
            if let rolled = audioSwitch.rollback(for:current),let streams,let track = currentVideo {
                audioRequest = rolled.previous.request
                returnToTrack(.audio(track,stable:rolled.previous.sound),streams:streams,keepPicture:!video)
                return
            }
        }
        if let track = currentVideo,let streams,let change = qualitySwitch.pending,change.target == track {
            let rollback = qualitySwitch.rollback(for:track)
            let automatic = pendingManualQuality != change.id && (automaticVideo != nil || pendingPremium == change.id)
            pendingPremium = nil
            pendingManualQuality = nil
            automaticVideo?.interrupt()
            automaticVideo?.rejected.reject(change.target)
            if let previous = previousCodecs { codecs = previous }
            previousCodecs = nil
            pendingCodec = nil
            if let rolled = rollback {
                let reason = QualitySwitchFailure.Reason.resolve(status:status,error:error,
                    decoder:Self.decoderFailed(error),network:network)
                returnToTrack(.quality(rolled,automatic:automatic,reason:reason),streams:streams)
                return
            }
            // No rollback exists in the refreshed response. Continue with
            // its own mirrors and the existing recovery attempt budget.
        }
        if live, let resolved = liveResolved {
            let liveFault = Live.failure(status: status, error: error)
            switch Live.recovery(liveFault) {
            case .seekToLiveEdge:
                player.seek(to:.positiveInfinity,toleranceBefore:.zero,toleranceAfter:.zero)
                notice = "已回到直播最新"
                return
            case .tryNextSource:
                switch Live.advance(resolved,candidate:liveLine,url:liveURLIndex) {
                case .nextSource(let candidate,let urlIndex,let play):
                    guard let target = play.secureURL else { break }
                    selectLiveRoute(resolved,index:candidate,url:urlIndex)
                    install(video:target,audio:nil,jump:0,autoplay:requestedPlay)
                    notice = "正在切换直播线路"
                    return
                case .reloadCurrentQuality(let qn):
                    guard liveTicket == nil else { return }
                    guard liveBudget.take() else {
                        finishRecovery("直播流恢复失败，请稍后重试",code:diagnosis.code)
                        return
                    }
                    requestLiveQuality(qn,recovery:true)
                    return
                }
            case .none:
                break
            }
        }
        if !storySwitching,storyPrompt == nil,owner == library?.account?.id {
            if video,!sound,fault == .other,status != 403,recoverDecoder(error) { return }
            let localDecoder = SourceRecovery.localDecoder(Self.decoderFailed(error),status:status,error:error)
            let failedFallback = audioRecovery.losslessDecoderFallback && currentAudio?.kind == .standard &&
                localDecoder && (audioOnly ? video : sound && !video)
            let skipAudioMirrors = failedFallback || AudioRecovery.skipMirrors(selected:currentAudio,video:video,
                sound:sound,listen:audioOnly,decoder:localDecoder,fault:fault)
            recordRecovery(skipAudioMirrors ? .ordinary : .check)
            if retryMedia(video:video,sound:sound,skipAudioMirrors:skipAudioMirrors) { return }
            if skipAudioMirrors,!offline,!live,!compatible {
                finishRecovery(AudioRecovery.decoderStop(options:audioOptions),code:error?.code ?? status)
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            if testingMedia {
                finishRecovery("模拟器备用轨道不可用",code:status)
                return
            }
            #endif
            if compatible {
                finishRecovery("兼容线路播放失败，请切回原线路",code:error?.code ?? status)
                return
            }
            if offline,!compatible {
                let failure = OfflinePlaybackFailure.classify(error)
                finishRecovery(failure.message,code:error?.code ?? status)
                offlineRetry = failure.canRetry
                return
            }
            if !offline,!live,let media = source,let streams {
                let next = recovery.next(fault,quality:quality,choices:qualities,audioOnly:audioOnly || (!video && sound))
                switch next {
                case .refresh:
                    refreshSource(media)
                    return
                case .lower(let qn):
                    if effectiveVideoMode.locked != nil {
                        finishRecovery("手动锁定的画质暂时无法播放，请重新选择画质或重试。",code:error?.code ?? status)
                        return
                    }
                    discardFailedPlayers()
                    recordRecovery(.lower)
                    recoveryHint = "备用线路不可用，正在尝试 " + qualityTitle(qn)
                    install(track:codecs.select(streams,qn),streams:streams,jump:requestedTime,autoplay:requestedPlay)
                    awaitCDNOutput("已切换至 " + qualityTitle(quality) + "，播放已恢复",recovery:true)
                    return
                case .stop: break
                }
            }
        }
        let text = network ? PlaybackLoadIssue.network.message : "媒体加载失败，请重试或查看播放信息"
        finishRecovery(text,code:error?.code ?? status)
    }

    private func finishRecovery(_ reason:String,code:Int,issue:PlaybackLoadIssue? = nil) {
        switch issue {
        case .login,.vip,.challenge,.limited,.restricted,.region,.charging,.privateVideo,.review,.takenDown,.removed:
            recordRecovery(.refused)
        default:recordRecovery(.failed)
        }
        retainSwitchPosition()
        var failed = retryForCurrentPart()
        if failed != nil {
            failed?.play = (requestedPlay || player.rate > 0) && !queuedAudioPause &&
                !sleepDeadlinePassed && !interruption.active && audioHandoff == nil
        }
        vibration.pause()
        stopStallProbe()
        monitor?.cancel(); monitor = nil
        tierWork?.cancel(); tierWork = nil
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        finishToken = nil
        clearFailureObservers()
        recoveryHint = nil; offlineRetry = false
        error = reason; errorCode = code; loadIssue = issue
        pause()
        retryPoint = failed
        busy = false; ready = false; buffering = false
    }

    private func applyRenewal(_ response:Streams,quality qn:Int,returning:TrackReturn? = nil) throws {
        guard let updated = codecs.directory(response) else {
            throw Failure("本次会话无法解码 AV1，新的播放地址没有提供其他可用编码")
        }
        if case .decoder(let plan)? = returning {
            guard installDecoder(plan,using:updated) else {
                throw Failure("重新获取后仍没有可解码的同档画面和音轨，请切换画质或选择兼容播放")
            }
            return
        }
        let mode = effectiveVideoMode
        let priorVoice = returning?.originalVoice
        let rejected = language == updated.language ? automaticVideo?.rejected : nil
        let pending = qualitySwitch.pending
        let manual = pending.map { $0.id == pendingManualQuality } ?? false
        let exact = manual ? codecs.exact(updated,qn) : nil
        let normal = mode.replacing(updated,current:qn,saving:automaticSaving,codecs:codecs,
                                    rejected:rejected ?? .init())
        let track:Streams.Track
        if let returning {
            guard updated.language == (priorVoice?.previous.language ?? language),let restored = PlaybackReissue.matching(
                returning.picture,in:updated,codecs:codecs),restored.id == qn else {
                throw Failure("平台没有返回原画质或原配音，请重新选择")
            }
            track = restored
        } else {
            guard let target = exact ?? normal else { throw Failure("新播放地址无法提供当前画质，请重试。") }
            track = target
        }
        // A quality rollback changes the picture only. Reconcile its sound
        // against the actual device and the newly issued audio directory.
        // Explicit audio/voice rollback still needs the previous selection.
        let renewedRequest:Int
        switch returning {
        case nil,.quality?:renewedRequest = renewedAudioRequest(updated)
        default:renewedRequest = audioRequest
        }
        let choice = returning?.selection(in:updated,request:renewedRequest,rate:rate) ??
            updated.selection(renewedRequest,rate:rate)
        let now = Date.now.timeIntervalSince1970
        func available(_ urls:[URL],audio:Bool) -> [URL] {
            let order = routeOrder(urls,preferred:audio ? chosenMirrors?.audio : chosenMirrors?.video,audio:audio)
            let candidates = returning == nil ? order : missingMedia.remaining(order,audio:audio)
            return PlaybackReissue.routes(candidates,now:now)
        }
        let video = available(track.urls,audio:false)
        let audio = available(choice.sound?.track.urls ?? [],audio:true)
        if let priorVoice {
            guard let current = streams,priorVoice.request == audioRequest,
                  priorVoice.listening == audioOnly,priorVoice.scope == historyScope,
                  priorVoice.item == source?.key,!inPictureInPicture,!requestingPicture,
                  PlaybackReissue.VoiceFallback(previous:priorVoice.previous,attempted:current).accepts(updated),
                  choice.sound != nil,!audio.isEmpty else {
                throw Failure("原配音或播放权限已变化，请重新选择配音")
            }
        }
        guard !video.isEmpty,choice.sound == nil || !audio.isEmpty else {
            throw Failure("新的播放地址不可用，请重新获取。")
        }
        if updated.isDash,currentAudio != nil,choice.sound == nil,!audioOnly {
            throw Failure("新播放地址缺少当前倍速可用的声音，请调整音质或倍速后重试。")
        }
        if let pending {
            let prior = PlaybackReissue.matching(pending.previous,in:updated,codecs:previousCodecs ?? codecs)
            let restorable = prior.flatMap { candidate -> Streams.Track? in
                let order = routeOrder(candidate.urls,preferred:chosenMirrors?.video)
                guard !PlaybackReissue.routes(missingMedia.remaining(order,audio:false),now:now).isEmpty else { return nil }
                return candidate
            }
            if pending.target.id == track.id,
               pendingCodec == nil || pendingCodec == VideoCodec.family(track.codec) {
                qualitySwitch.reissue(previous:restorable,target:track,for:pending.id)
            } else {
                qualitySwitch.reset()
                pendingManualQuality = nil
                pendingPremium = nil
                if let previousCodecs { codecs = previousCodecs }
                previousCodecs = nil
                pendingCodec = nil
                notice = "新线路不提供刚选择的画质或编码，已保留可用设置"
            }
        }
        if let change = audioSwitch.pending {
            if let sound = choice.sound {
                let request = change.previous.request
                let oldChoice = PlaybackReissue.sound(change.previous.sound,in:updated,request:request,rate:rate)
                let previous = oldChoice.sound.flatMap { candidate -> AudioChoiceState? in
                    let order = routeOrder(candidate.track.urls,preferred:chosenMirrors?.audio,audio:true)
                    guard candidate != sound,!PlaybackReissue.routes(missingMedia.remaining(order,audio:true),
                        now:now).isEmpty else { return nil }
                    return .init(request:request,sound:candidate)
                }
                audioSwitch.reissue(previous:previous,target:.init(request:audioRequest,sound:sound),for:change.id)
                if choice.reason == .unavailable { manualSound = nil }
            } else {
                audioSwitch.reset()
                manualSound = nil
            }
        }
        streams = updated
        if renewedRequest != audioRequest {
            audioRequest = renewedRequest
            routeAudio.handled()
        }
        if let priorVoice {
            audioRequest = priorVoice.previousRequest
            if !audioOnly { subtitles.voiceChanged() }
            languages = updated.languages.isEmpty ? priorVoice.languages : updated.languages
        } else if !updated.languages.isEmpty { languages = updated.languages }
        busy = false
        let resume = !expireSleepTimer() && requestedPlay && !interruption.active && !queuedAudioPause
        discardFailedPlayers()
        setVideoMode(mode)
        if let rejected { automaticVideo?.rejected = rejected }
        install(track:track,streams:updated,jump:requestedTime,autoplay:resume,selection:choice,
                partRoutes:(video:video,audio:audio))
        if let returning { reportReturn(returning) }
        awaitCDNOutput("新线路已就绪，播放已恢复",recovery:true)
    }

    private func refreshSource(_ media:Media,expired:Bool = false,returning:TrackReturn? = nil) {
        let expectedScope = historyScope
        let token = iteration
        let route = trackOutput,manifest = streams?.response
        let qn = returning?.picture.id ?? (quality > 0 ? quality : 80)
        let activeLanguage = language
        let voice = returning?.originalVoice
        let selected = voice?.previous.language ?? activeLanguage
        let preference = codecs.preference(.playback())
        retryPoint = retryForCurrentPart()
        let expectedUser = owner
        let expected = player.currentItem
        clearFailureObservers()
        let pair = failurePair
        let secondary = sound.currentItem
        player.pause(); sound.pause()
        playing = false; ready = false; buffering = false; busy = true
        stage = "refresh"
        // No callback from the failed pair may pull the recovery cursor
        // back to the last decoded frame, or restart an old audio clock.
        pendingSeek = nil
        audioSeek = nil
        expected?.cancelPendingSeeks()
        secondary?.cancelPendingSeeks()
        refreshControl = currentRefreshOwner
        recordRecovery(expired ? .expired : .refresh)
        if case .decoder? = returning { recoveryHint = "解码失败，正在重新获取同画质的备选编码" }
        else if voice != nil { recoveryHint = "原配音地址已过期，正在重新获取" }
        else { recoveryHint = expired ? "播放地址已过期，正在重新获取" : "正在重新获取播放地址" }
        refreshWork?.cancel()
        refreshWork = Task { [weak self] in
            do {
                try Task.checkCancellation()
                guard self?.iteration == token,self?.library?.account?.id == expectedUser,
                      self?.library?.historyScope == expectedScope,self?.historyScope == expectedScope,
                      self?.library?.privacy.locked == false else { throw Failure("播放会话已变化，请重新打开视频") }
                let revision = await Service.shared.playbackRevision
                try Task.checkCancellation()
                let updated:Streams
                if returning != nil {
                    if let voice {
                        guard voice.revision == revision,voice.scope == expectedScope,voice.item == media.key,
                              self?.audioOnly == voice.listening,self?.audioRequest == voice.request else {
                            throw Failure("配音或播放配置已变化，请重新选择")
                        }
                    }
                    guard let scope = expectedScope,self?.canReturnToLocalTrack == true,
                          self?.failurePair == pair,self?.ownsTrackOutput(route) == true,
                          self?.streams?.response == manifest,self?.source?.key == media.key else {
                        throw Failure("播放会话或输出设备已变化，请重新选择画质")
                    }
                    if qn == 129 {
                        updated = try await Service.shared.fetchVideoTier(media,quality:qn,language:selected,
                            scope:scope,revision:revision,preference:preference)
                    } else {
                        updated = try await Service.shared.voiceTracks(for:media,quality:qn,language:selected,
                            scope:scope,revision:revision,preference:preference)
                    }
                } else {
                    updated = try await Service.shared.streams(for:media,quality:qn,language:selected,preference:preference)
                }
                let latestRevision = await Service.shared.playbackRevision
                try Task.checkCancellation()
                guard let self,self.iteration == token,self.failurePair == pair,self.sound.currentItem === secondary,
                      self.player.currentItem === expected,self.source?.key == media.key else { return }
                guard !self.stopForRefusal(videoStatus:0,audioStatus:0) else { return }
                if returning != nil {
                    guard self.canReturnToLocalTrack,self.streams?.response == manifest,
                          self.ownsTrackOutput(route),self.language == activeLanguage else {
                        throw Failure("播放会话或输出设备已变化，请重新选择画质")
                    }
                }
                guard revision == latestRevision else { throw Failure("播放配置已变化，请重新获取播放地址") }
                guard selected.isEmpty || selected == updated.language else { throw AdaptiveVideoPolicy.MissingVoice() }
                guard self.library?.account?.id == expectedUser,self.historyScope == expectedScope,
                      self.library?.historyScope == expectedScope,self.library?.privacy.locked == false else {
                    throw Failure("播放会话已变化，请重新打开视频")
                }
                self.recordRecovery(.received)
                self.recoveryHint = PlaybackRecoveryTrace.Step.received.rawValue
                try self.applyRenewal(updated,quality:qn,returning:returning)
            } catch {
                guard let self,self.iteration == token,!Task.isCancelled,self.failurePair == pair,
                      self.sound.currentItem === secondary,self.player.currentItem === expected,
                      self.source?.key == media.key else { return }
                let issue = self.ordinaryLoad ? PlaybackLoadIssue.load(error) : nil
                self.finishRecovery(issue?.message ?? error.localizedDescription,
                    code:(error as? Failure)?.code ?? (error as NSError).code,issue:issue)
            }
        }
    }

    private static func forward(_ item:AVPlayerItem) -> Double {
        let position = item.currentTime()
        guard position.isNumeric else { return 0 }
        return item.loadedTimeRanges.reduce(0.0) { result,value in
            let range = value.timeRangeValue
            guard CMTimeRangeContainsTime(range,time:position) else { return result }
            let remaining = CMTimeRangeGetEnd(range).seconds - position.seconds
            return remaining.isFinite ? max(result,remaining) : result
        }
    }
    private func inspectOutput(_ main:AVPlayerItem) -> Bool {
        guard main === player.currentItem else { return false }
        guard !live,!storySwitching,storyPrompt == nil,!changingLanguage,!player.isExternalPlaybackActive,
              !inPictureInPicture else {
            surfaceWatch = SurfaceWatch()
            trackWatch = AudioTrackWatch()
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        let running = main.status == .readyToPlay && player.timeControlStatus == .playing && pendingSeek == nil
        if !audioOnly,let display,display.player === player || display.player == nil {
            // Output readiness alone cannot confirm a pending startup seek.
            let size = main.presentationSize
            let view = display.viewIfLoaded
            let visible = view?.window?.windowScene?.activationState == .foregroundActive &&
                (view?.bounds.width ?? 0) > 1 && (view?.bounds.height ?? 0) > 1 && view?.isHidden != true
            let attached = display.player === player
            let rendered = attached && main.status == .readyToPlay && size.width > 0 && size.height > 0 && display.isReadyForDisplay
            if visible && rendered {
                if awaitingPortraitOutput,pendingSeek == nil { awaitingPortraitOutput = false }
                updateBulletPlacement(display)
            }
            #if DEBUG && targetEnvironment(simulator)
            if surfaceProbeEnabled {
                updateSurfaceProbe(rendered:visible && rendered)
            }
            #endif
            if rendered,pendingSeek == nil,!firstFrame {
                firstFrame = true
                waitingForSwitchFrame = false
                if !awaitingPartOutput { confirmDrawerSelection() }
                if let source = self.source,source.episode > 0,let scope = self.historyScope {
                    self.library?.didRenderEpisode(source,scope:scope)
                }
            }
            let direct = !requestingPicture && !usingProjection && !dlna.active && !dlna.busy &&
                !interacting && !bulletScrubbing && dragPreview == nil && library?.privacy.locked == false
            let paused = !requestedPlay && player.timeControlStatus == .paused
            let pausedLoss = !rendered && (firstFrame || !attached) && main.status == .readyToPlay &&
                paused && pendingSeek == nil
            let switched = waitingForSwitchFrame && !firstFrame && pendingSeek == nil && main.status == .readyToPlay &&
                (paused || (running && requestedPlay && !queuedAudioPause))
            switch surfaceWatch.check(now:now,visible:visible && direct,starting:running,hasFrame:rendered,
                inline:!inFullScreen,token:.init(main,display),pausedLoss:pausedLoss,
                position:!rendered && running ? main.currentTime().seconds : nil,
                switched:switched,resumeIntent:requestedPlay) {
            case .wait: break
            case .rebind:
                // Keep the same item, playback position and audio player. Only
                // reattach our own inline surface, never AVKit's PiP window.
                if attached { display.player = nil }
                display.player = player
                (display.parent as? PlayerViewport)?.refreshPlacement()
            case .replace:
                if offline {
                    finishRecovery("本机视频没有显示画面，请重试或检查缓存文件",code:0)
                    return true
                }
                return scheduleSwitch(main,video:true,outputMissing:true)
            }
        } else { surfaceWatch = SurfaceWatch() }
        if let audio = audioOnly ? main : sound.currentItem {
            let active = running && audio.status == .readyToPlay
            let selected = active && audio.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
            if trackWatch.missing(now:now,expected:audioOnly || sound.currentItem != nil,ready:active,selected:selected) {
                if offline {
                    finishRecovery("缓存音轨中没有可播放的声音，请检查缓存文件",code:0)
                    return true
                }
                return scheduleSwitch(main,video:audioOnly,outputMissing:true)
            }
        } else { trackWatch = AudioTrackWatch() }
        return false
    }
    private func observeOnlineSeek(_ main:AVPlayerItem) {
        guard let id = pendingSeek,var window = onlineSeek,id == window.ticket else { return }
        let active = !usingProjection && !interruption.active && !inPictureInPicture &&
            !player.isExternalPlaybackActive && UIApplication.shared.applicationState == .active
        let readyNow = ready && main.status == .readyToPlay && error == nil
        let status = player.timeControlStatus
        // A manual PiP layer still preparing in the foreground waits on
        // this ticket. Only a real output takeover relinquishes the clock.
        if window.resumingSource && (!active || dlna.active) {
            // Background audio, PiP and routes own their own clock. Do not
            // leave a foreground presentation lock waiting for an absent view.
            pendingSeek = nil
            samplePosition()
            return
        }
        let result = window.observe(ticket:id,seconds:main.currentTime().seconds,
            now:ProcessInfo.processInfo.systemUptime,eligible:active && readyNow,
            running:readyNow && status == .playing && player.rate > 0,
            waiting:status == .waitingToPlayAtSpecifiedRate,wantsPlay:requestedPlay)
        switch result {
        case .expired,.reached:
            // Release our presentation lock only. AVFoundation still owns its
            // pending work. An old callback cannot clear a newer seek ticket.
            finishSponsorReturn(id,finished:result == .reached || window.arrived(main.currentTime().seconds))
            pendingSeek = nil
            samplePosition()
            if result == .reached,requestedPlay { resumeAlignedSound() }
            if let source = activeBulletSource,bulletWindow.source == source { fetchBullets(discontinuity:true) }
            updateNowPlaying()
        case .hold,.waiting:
            onlineSeek = window
            if seekWaiting != (result == .waiting) { seekWaiting = result == .waiting }
        }
    }
    private func inspectLocalSeek(_ main:AVPlayerItem,now:TimeInterval) -> Bool {
        let foreground = offline && !usingProjection && !interruption.active && !player.isExternalPlaybackActive &&
            UIApplication.shared.applicationState == .active
        func local(_ item:AVPlayerItem?) -> Bool {
            foreground && item?.status == .readyToPlay && (item?.asset as? AVURLAsset)?.playbackAddress.isFileURL == true
        }
        let videoExpired = seekDeadline.expired(ticket:pendingSeek,now:now,eligible:local(main))
        let soundExpired = audioSeekDeadline.expired(ticket:audioSeek,now:now,eligible:local(sound.currentItem))
        guard videoExpired || soundExpired else { return false }
        recover(video:videoExpired,sound:soundExpired,error:PlayerTimeoutRecovery.localSeek)
        return true
    }

    // Advisory only. The existing stall watchdog still owns automatic same-
    // quality retries. The suggestion never invokes changeQuality by itself.
    // VideoPlaybackUseCase.shouldUseAdaptiveDashPlayback. AVPlayer does not
    // consume Media3's DASH manifest. Only switch between representations
    // returned for this video. Never substitute an advertised quality.
    private final class AutomaticVideo {
        let cap:Int
        var rejected = AdaptiveVideoPolicy.Rejections()
        var transition:AdaptiveVideoPolicy.Transition?
        let network = NWPathMonitor()
        var policy = AdaptiveVideoPolicy()
        var handlingStarvation = false
        var last:PlaybackNetworkSpeedPolicy.Sample?
        var lastPoll = -Double.infinity
        var ticket:UUID?
        var pair:UUID?
        var seek:UInt?
        var link:PlaybackQualityMode.Connection?
        var saver:PlaybackQualityMode.Saver?
        var sampledRate:Float?
        init(cap:Int) {
            self.cap = cap
            network.start(queue:DispatchQueue.global(qos:.utility))
        }
        deinit { network.cancel() }
        func interrupt() {
            last = nil
            ticket = nil
            handlingStarvation = false
            policy.interrupt()
        }
    }
    private var upgrade:VideoQualityStandby?
    @ObservationIgnored private var upgradeWork:Task<Void,Never>?
    private var preparingQuality:Int?
    private func cancelUpgrade(preservingManual:Bool = false) {
        guard let upgrade else { return }
        if preservingManual,tierRequest != nil { return }
        self.upgrade = nil
        preparingQuality = nil
        upgradeWork?.cancel()
        upgradeWork = nil
        upgrade.stop()
    }

    // Keep the existing player and its visible frame until a higher DASH
    // representation has data near the advancing position. Downgrades and
    // urgent recovery must never wait for a speculative decoder.
    private func prepareUpgrade(_ target:Streams.Track,from original:Streams.Track,streams:Streams,
                                explicit:Bool,premium:PremiumStart? = nil) -> Bool {
        guard upgrade == nil,target.id >= original.id,target.bandwidth > 0,
              premium != nil || target.bandwidth > original.bandwidth,
              original.bandwidth > 0,target.hasDashByteRanges,!ProcessInfo.processInfo.isLowPowerModeEnabled,
              !requestingPicture,!sleepDeadlinePassed,let main = player.currentItem,canAdaptVideo(main),
              player.timeControlStatus == .playing,player.rate == rate,let media = source,
              let scope = historyScope,let pair = logPair,let audio = currentAudio,
              let audioItem = sound.currentItem,sound.timeControlStatus == .playing,
              let url = routeOrder(target.urls,preferred:chosenMirrors?.video).first,
              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970),
              let stage = AdaptiveVideoPolicy.Upgrade(position:main.currentTime().seconds,
                  time:ProcessInfo.processInfo.systemUptime,rate:rate,buffer:Self.forward(main),explicit:explicit)
        else { return false }
        let ordinaryNetwork = automaticVideo?.network ?? weakMonitor ?? portraitProbe ?? preheatMonitor
        let network = premium?.network ?? ordinaryNetwork
        let initialPath = network?.currentPath
        if let initialPath,initialPath.status != .satisfied || initialPath.isConstrained { return false }
        let link = initialPath.map(Self.playbackConnection)
        let visit = iteration,seek = seekRevision,route = trackOutput,detail = seat.detail
        let mode = effectiveVideoMode,requested = audioRequest,selection = automaticVideo
        let saver = PlaybackQualityMode.saver()
        let candidate = VideoQualityStandby(asset(url))
        let manual = explicit ? AdaptiveVideoPolicy.TierRead(pair:pair,response:streams.response,
            quality:target.id,stage:.preparing) : nil
        let pause = audioPauseRevision
        selectionChanged()
        upgrade = candidate
        preparingQuality = target.id
        if let manual {
            tierRequest = manual
            showFeedback(.message("正在准备 " + qualityTitle(target.id),"hourglass"))
        }
        upgradeWork = Task { @MainActor [weak self,weak main,weak audioItem] in
            var invalidated = false
            defer {
                candidate.stop()
                if let self,let manual,self.tierRequest?.id == manual.id { self.tierRequest = nil }
                if let self,self.upgrade === candidate {
                    self.upgrade = nil
                    self.preparingQuality = nil
                    self.upgradeWork = nil
                }
            }
            while !Task.isCancelled {
                guard let self,let main,let audioItem,self.upgrade === candidate,
                      self.iteration == visit,self.logPair == pair,self.historyScope == scope,self.seat.detail == detail,
                      self.source?.key == media.key,self.source?.cid == media.cid,self.source?.bv == media.bv,
                      self.ownsTrackOutput(route),self.audioRequest == requested,
                      self.currentVideo == original,self.currentAudio == audio,self.sound.currentItem === audioItem,
                      self.player.currentItem === main,!self.sleepDeadlinePassed,self.effectiveVideoMode == mode,
                      self.automaticVideo === selection,PlaybackQualityMode.saver() == saver,
                      let latest = self.streams,latest.response == streams.response,latest.variants.contains(target),
                      !self.requestingPicture,self.reportedDenial == nil else { return }
                if let manual {
                    guard self.tierRequest?.id == manual.id,self.canRetainTier,
                          UIApplication.shared.applicationState == .active else { return }
                    let path = network?.currentPath
                    let connected = path.map { $0.status == .satisfied } ?? true
                    let changed = path.map { Self.playbackConnection($0) != link } ?? false
                    invalidated = invalidated || self.seekRevision != seek || self.audioPauseRevision != pause ||
                        self.rate != stage.rate || !self.requestedPlay || self.player.timeControlStatus != .playing ||
                        self.sound.timeControlStatus != .playing || changed
                    switch AdaptiveVideoPolicy.TierRead.handoff(start:stage.time,now:ProcessInfo.processInfo.systemUptime,
                        invalidated:invalidated,online:connected,positioning:self.positioningForTier) {
                    case .expired:
                        self.notice = "画质准备超时，已保留原画质"
                        return
                    case .wait(let status):
                        candidate.stop()
                        invalidated = true
                        if self.tierRequest?.stage != status { self.tierRequest?.stage = status }
                        do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
                        continue
                    case .installCurrent:
                        candidate.stop()
                        guard self.canStartTrackChange,self.codecs.exact(latest,target.id) == target,
                              self.routeOrder(target.urls,preferred:self.chosenMirrors?.video).first == url,
                              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970) else {
                            self.notice = "画质线路已变化，请重新选择"
                            return
                        }
                        self.upgrade = nil
                        self.preparingQuality = nil
                        self.upgradeWork = nil
                        self.tierRequest = nil
                        self.changeQuality(target.id,receiver:nil,allowStandby:false)
                        return
                    case .keepPreparing:break
                    }
                }
                guard self.seekRevision == seek,self.rate == stage.rate,self.player.rate == stage.rate,
                      self.player.timeControlStatus == .playing,self.canAdaptVideo(main) else { return }
                if let premium {
                    guard self.allowsPremium(premium),self.premiumCandidates(latest).contains(target.id)
                    else { return }
                }
                if let path = network?.currentPath {
                    guard path.status == .satisfied,Self.playbackConnection(path) == link else { return }
                }
                let position = main.currentTime().seconds
                let ready = candidate.prepared(near:position,rate:stage.rate)
                switch stage.action(now:ProcessInfo.processInfo.systemUptime,position:position,
                                    ready:ready,failed:candidate.failed) {
                case .discard:
                    guard explicit else { return }
                    invalidated = true
                    continue
                case .failed:
                    if explicit { self.notice = "未能准备所选清晰度，已保留原画质" }
                    else { self.automaticVideo?.rejected.reject(target) }
                    return
                case .wait:
                    do { try await Task.sleep(for:.milliseconds(45)) } catch { return }
                case .take:
                    guard self.routeOrder(target.urls,preferred:self.chosenMirrors?.video).first == url,
                          PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970),
                          self.sound.timeControlStatus == .playing,
                          explicit || self.automaticVideo?.rejected.contains(target) != true,
                          let prepared = candidate.take() else { return }
                    // Nothing can suspend from the final ownership check to
                    // installing the item. Never rewind to the menu tap time.
                    self.upgrade = nil
                    self.preparingQuality = nil
                    self.upgradeWork = nil
                    self.qualitySwitch.begin(from:original,to:target,position:position,autoplay:true)
                    self.pendingManualQuality = explicit ? self.qualitySwitch.pending?.id : nil
                    self.pendingPremium = premium != nil ? self.qualitySwitch.pending?.id : nil
                    self.install(track:target,streams:latest,jump:position,autoplay:true,
                        selection:latest.selection(requested,rate:self.rate),prepared:prepared)
                    if !explicit { self.rememberAutomaticChange(from:pair,streams:latest) }
                    return
                }
            }
        }
        return true
    }

    private var automaticVideo:AutomaticVideo?
    private var videoMode:AdaptiveVideoPolicy.Mode = .preset
    @ObservationIgnored private var pendingManualQuality:UUID?
    private var effectiveVideoMode:AdaptiveVideoPolicy.Mode {
        let defaults = UserDefaults.standard
        return videoMode.active(automatic:defaults.bool(forKey:PlaybackQualityMode.autoKey),
                                segments:defaults.bool(forKey:PlaybackQualityMode.segmentKey))
    }
    private func setVideoMode(_ mode:AdaptiveVideoPolicy.Mode) {
        selectionChanged()
        cancelTierRequest()
        cancelUpgrade()
        videoMode = mode
        automaticVideo = effectiveVideoMode.cap.map { AutomaticVideo(cap:$0) }
    }
    // Media3 can move between representations without replacing the item.
    // AVPlayer replaces both items. Keep one connection between the open
    // menu and its replacement only until this automatic change settles.
    private func rememberAutomaticChange(from pair:UUID,streams:Streams) {
        guard let session = automaticVideo,let change = qualitySwitch.pending,
              pendingManualQuality == nil,pendingCodec == nil,let active = logPair,active != pair,
              let source,let historyScope,change.target == currentVideo,
              self.streams?.response == streams.response else { return }
        session.transition = .init(iteration:iteration,response:streams.response,change:change.id,
            fromPair:pair,toPair:active,route:trackOutput,media:source.key,scope:historyScope,
            previous:change.previous.id,target:change.target.id)
    }
    private func takeOverQuality(_ quality:Int,streams:Streams,menu:UUID,pair:UUID,
                                 session:AutomaticVideo,transition:AdaptiveVideoPolicy.Transition) {
        guard ready,!busy,!live,!offline,!audioOnly,!compatible,!checkingMP4,
              !usingProjection,!requestingPicture,!inPictureInPicture,!player.isExternalPlaybackActive,
              !dlna.busy,!dlna.active,!controlsLocked,!changingLanguage,!storySwitching,storyPrompt == nil,
              !interruption.active,displacedIntent == nil,dragPreview == nil,choosingCDN == nil,
              pendingCodec == nil,pendingManualQuality == nil,audioSwitch.pending == nil,
              error == nil,reportedDenial == nil,recoveryHint == nil,!awaitingSound,
              UIApplication.shared.applicationState == .active,let source,let historyScope,
              let main = player.currentItem,main.status != .failed,player.status != .failed,
              sound.status != .failed,sound.currentItem?.status != .failed,
              let change = qualitySwitch.pending,change.target == currentVideo,
              ownsTrackOutput(transition.route),
              let action = transition.manual(quality,menu:menu,pair:pair,route:trackOutput,
                  iteration:iteration,response:streams.response,change:change.id,media:source.key,scope:historyScope),
              let requested = codecs.exact(streams,quality) else { return }
        // A freshly installed item can report zero until its resume seek
        // finishes. Preserve either a later user seek or a native pause.
        let visible = PlayerRestart.sample(main.currentTime().seconds,
            playable:firstFrame && main.status == .readyToPlay,seeking:pendingSeek != nil)
        guard let position = AdaptiveVideoPolicy.Transition.position(visible:visible,
            requested:requestedTime,original:change.position) else { return }
        let resume = main.status == .readyToPlay ? trackChangePlayIntent : requestedPlay
        session.interrupt()
        session.transition = nil
        selectionChanged()
        initialQualityCheck = nil
        let track:Streams.Track
        switch action {
        case .adopt:
            // Let the existing first-frame check commit the manual lock.
            pendingManualQuality = change.id
            return
        case .restore:
            // This tier was already confirmed. A new gate from it to
            // itself would reinstall the same broken item on failure.
            qualitySwitch.reset()
            track = change.previous
            setVideoMode(.manual(track.id))
        case .replace:
            // begin retains the last confirmed track for one rollback.
            // A failed manual switch must not restart the interrupted one.
            session.rejected.reject(change.target)
            track = requested
            qualitySwitch.begin(from:change.previous,to:track,position:position,autoplay:resume)
            pendingManualQuality = qualitySwitch.pending?.id
        }
        recovery = SourceRecovery()
        install(track:track,streams:streams,jump:position,autoplay:resume,
                selection:Streams.AudioChoice(sound:currentAudio,reason:nil))
    }
    private var automaticSaving:Bool {
        let path = automaticVideo?.network.currentPath
        guard let path else { return PlaybackQualityMode.saver() == .always }
        return Self.playbackConnection(path).saving(PlaybackQualityMode.saver())
    }
    private func adaptiveTracks(_ streams:Streams,_ current:Streams.Track,cap:Int) -> [Streams.Track] {
        let all = AdaptiveVideoPolicy.ladder(streams,current:current,codecs:codecs,cap:cap)
        guard let preferred = chosenMirrors?.video,let host = preferred.host?.lowercased(),
              let source,let historyScope else { return all }
        let now = Date.now.timeIntervalSince1970,uptime = ProcessInfo.processInfo.systemUptime
        guard !cdnHealth.cooling(preferred,item:source.key,session:historyScope.session,now:uptime) else { return [] }
        return all.filter { track in
            track == current || missingMedia.alternatives(track.urls).contains {
                $0.host?.lowercased() == host && PlaybackCDN.allowed($0,now:now)
            }
        }
    }
    private var automaticMenuCap:Int? {
        guard let streams,let track = currentVideo,let source,source.kind == .video,
              source.episode == 0,source.interactive != true,currentAudio?.track.hasDashByteRanges == true,
              !usingProjection,!compatible,!offline,!live,!audioOnly else { return nil }
        let tracks = adaptiveTracks(streams,track,cap:0)
        guard tracks.count > 1 else { return nil }
        return tracks.map(\.id).max()
    }
    private var hasAdaptiveChoices:Bool {
        guard automaticVideo != nil,effectiveVideoMode.cap != nil,!dlna.active,
              currentVideo?.id == quality else { return false }
        return automaticMenuCap != nil
    }
    var qualityControlTitle:String {
        if usesEditedSource { return "临时线路" }
        if let pendingTier {
            if pendingTier.stage == .offline { return "等待网络" }
            if pendingTier.stage == .positioning || pendingTier.stage == .preparing {
                return pendingTier.stage.rawValue + " · " + qualityTitle(pendingTier.quality)
            }
            return "获取 " + (Pai.quality[pendingTier.quality] ?? String(pendingTier.quality))
        }
        if let preparingQuality { return "准备 " + (Pai.quality[preparingQuality] ?? String(preparingQuality)) }
        let tier = Pai.quality[quality] ?? "清晰度"
        return hasAdaptiveChoices ? "自动 · " + tier : tier
    }
    func qualityActionTitle(_ row:Streams.QualityOption) -> String {
        if let pendingTier,row.id == pendingTier.quality { return row.name + " · " + pendingTier.stage.rawValue }
        if row.id == preparingQuality { return row.title + " · 准备中" }
        if row.id == 0 { return hasAdaptiveChoices ? qualityControlTitle : row.title }
        guard row.id == quality,row.available,hasAdaptiveChoices else { return row.title }
        return row.title + " · 自适应中，点按锁定"
    }
    private func beginAutomaticVideo(_ mode:PlaybackQualityMode,track:Streams.Track,
                                     streams:Streams,item:Media,inherited:AdaptiveVideoPolicy.Mode?) {
        guard item.kind == .video,item.episode == 0,item.interactive != true,
              !audioOnly,!offline,!live,streams.isDash,track.id > 0 else { setVideoMode(.preset); return }
        if let inherited {
            // A manual tier that is absent from this part uses the confirmed
            // playable fallback, not a fictitious lock on an unavailable URL.
            setVideoMode(inherited.locked == nil ? inherited : .manual(track.id))
        } else if mode.automatic,UserDefaults.standard.bool(forKey:PlaybackQualityMode.segmentKey),
                  track.hasDashByteRanges,track.bandwidth > 0 {
            // A temporary data-saver ceiling does not become the permanent
            // maximum of the adaptive session. The ladder still enforces
            // codec, range, failed representations and the active link.
            let ceiling = mode.limited ?
                (Self.startupVideo(streams,key:0,saving:false,codecs:codecs)?.id ?? track.id) : track.id
            setVideoMode(.automatic(cap:max(ceiling,track.id),explicit:false))
        } else { setVideoMode(.preset) }
    }
    private func canAdaptVideo(_ main:AVPlayerItem) -> Bool {
        guard !usesEditedSource else { return false }
        guard partSelection == nil,ready,firstFrame,requestedPlay,!busy,!live,!audioOnly,!offline,!usingProjection,
              !compatible,!checkingMP4,!changingLanguage,!storySwitching,storyPrompt == nil,
              !dlna.active,!dlna.busy,!inPictureInPicture,!player.isExternalPlaybackActive,
              !interacting,!controlsLocked,dragPreview == nil,onlineSeek == nil,
              heldRate.previous == nil,zoomScale <= 1.01,displacedIntent == nil,!interruption.active,
              !awaitingPortraitOutput,seat.floating == nil,seat.ownsDetail || portraitPager,
              main === player.currentItem,main.status == .readyToPlay,player.timeControlStatus != .paused,
              canStartTrackChange,error == nil,recoveryHint == nil,qualityFailure == nil,
              UIApplication.shared.applicationState == .active,
              let library,library.activeVideo === self,!library.showLogin,!library.privacy.locked,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,let source,source.episode == 0,source.interactive != true,
              let picture = currentVideo,picture.id == quality,picture.hasDashByteRanges,
              let audio = currentAudio,audio.track.hasDashByteRanges,
              let soundItem = sound.currentItem,soundItem.status == .readyToPlay,
              let streams,streams.isDash,streams.selection(audioRequest,rate:rate).sound == audio,
              let position = PlayerRestart.sample(main.currentTime().seconds,playable:true,seeking:false),
              duration.isFinite,position > 2,duration - position > 15 * max(1,Double(rate)) else { return false }
        return true
    }
    private func observeAutomaticVideo(_ main:AVPlayerItem) {
        guard let session = automaticVideo,upgrade == nil,tierRequest == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - session.lastPoll >= 0.85 else { return }
        guard effectiveVideoMode.cap != nil else { setVideoMode(.preset); return }
        if session.ticket != nil {
            guard now - session.lastPoll > 3 else { return }
            session.interrupt()
        }
        session.lastPoll = now
        let path = session.network.currentPath
        guard path.status == .satisfied,let pair = logPair,canAdaptVideo(main) else {
            session.interrupt()
            return
        }
        let link = Self.playbackConnection(path)
        let preference = PlaybackQualityMode.saver()
        let speed = rate
        let seek = seekRevision
        if session.pair != pair || session.seek != seek || session.link != link ||
           session.saver != preference || session.sampledRate != speed {
            session.interrupt()
            session.pair = pair
            session.seek = seek
            session.link = link
            session.saver = preference
            session.sampledRate = speed
        }
        let ticket = UUID()
        session.ticket = ticket
        main.fetchAccessLog { [weak self,weak main,weak session] log in
            let sample:PlaybackNetworkSpeedPolicy.Sample?
            if let events = log?.events,let event = events.last {
                sample = .init(eventCount:events.count,started:event.playbackStartDate,
                    bytes:event.numberOfBytesTransferred,time:ProcessInfo.processInfo.systemUptime,
                    observedBitrate:event.observedBitrate)
            } else { sample = nil }
            Task { @MainActor [weak self,weak main,weak session] in
                guard let self,let main,let session,self.automaticVideo === session,session.ticket == ticket else { return }
                session.ticket = nil
                let currentPath = session.network.currentPath
                guard currentPath.status == .satisfied,Self.playbackConnection(currentPath) == link,
                      self.rate == speed,PlaybackQualityMode.saver() == preference,
                      ProcessInfo.processInfo.systemUptime - now <= 2,
                      pair == self.logPair,self.seekRevision == seek,self.canAdaptVideo(main) else {
                    session.interrupt()
                    return
                }
                self.applyVideoSample(sample,main:main,session:session,path:currentPath)
            }
        }
    }
    private func applyVideoSample(_ sample:PlaybackNetworkSpeedPolicy.Sample?,main:AVPlayerItem,
                                  session:AutomaticVideo,path:NWPath) {
        let defaults = UserDefaults.standard
        guard effectiveVideoMode.cap != nil,automaticVideo === session,
              let streams,let current = currentVideo,let audio = currentAudio else { return }
        let saving = Self.playbackConnection(path).saving(PlaybackQualityMode.saver(defaults))
        let cap = saving ? min(32,session.cap) : session.cap
        let ladder = adaptiveTracks(streams,current,cap:session.cap).filter { $0 == current || !session.rejected.contains($0) }
        guard ladder.count > 1 else { session.interrupt(); return }
        // Only count bytes transferred by this video item. A stale observed
        // bitrate, the declared media bitrate and the audio log cannot promote it.
        var throughput:Double = 0
        if let sample,let previous = session.last,
           let result = PlaybackNetworkSpeedPolicy.reading(sample,after:previous),!result.estimated {
            throughput = Double(result.bytesPerSecond) * 8
        }
        session.last = sample
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let choices = ladder.filter { $0.id <= cap || $0 == current }
        session.handlingStarvation = choices.contains { $0.bandwidth < current.bandwidth && $0.id <= current.id }
        if session.handlingStarvation,weakOffer != nil { weakOffer = nil }
        let now = ProcessInfo.processInfo.systemUptime
        let target:Streams.Track?
        if current.id > cap {
            target = session.policy.restrictedTarget(choices,current:current,cap:cap,now:now)
        } else {
            target = session.policy.target(ladder:choices,current:current,now:now,
                throughput:throughput,buffer:Self.forward(main),waiting:waiting,rate:Double(rate))
        }
        guard let target,target != current,target.id <= cap else { return }
        samplePosition()
        guard clock.isFinite,clock > 0,requestedPlay,player.timeControlStatus != .paused else { return }
        session.interrupt()
        weakOffer = nil
        if prepareUpgrade(target,from:current,streams:streams,explicit:false) { return }
        let previousPair = failurePair
        qualitySwitch.begin(from:current,to:target,position:clock,autoplay:requestedPlay)
        install(track:target,streams:streams,jump:clock,autoplay:requestedPlay,
                selection:Streams.AudioChoice(sound:audio,reason:nil))
        rememberAutomaticChange(from:previousPair,streams:streams)
    }

    @ObservationIgnored private var recoverySelection = AdaptiveVideoPolicy.Selection()
    private var preparingSelection:Bool {
        partSelection != nil || tierRequest != nil || upgrade != nil || choosingCDN != nil || changingLanguage
    }
    private func selectionChanged() {
        recoverySelection.changed()
        // A cancelled request can leave the same item installed. Drop its
        // old stall evidence without recording an answer or a recovery.
        weakTracker = WeakPlayback()
        suspendWeakPlayback()
    }
    @ObservationIgnored private var weakMonitor:NWPathMonitor?
    @ObservationIgnored private var weakRoute:AdaptiveVideoPolicy.WeakRoute?
    @ObservationIgnored private var weakLearning = WeakPlayback.Learning()
    @ObservationIgnored private var weakTracker = WeakPlayback()
    private(set) var weakOffer:WeakPlayback.Offer?
    private var weakNow:Int { Int(ProcessInfo.processInfo.systemUptime*1000) }
    private var weakAllowed:Bool {
        guard !usesEditedSource else { return false }
        guard partSelection == nil,ready,!busy,firstFrame,requestedPlay,!offline,!live,!audioOnly,!usingProjection,!compatible,!checkingMP4,
              canStartTrackChange,!preparingSelection,pendingCodec == nil,!awaitingSound,
              !dlna.active,!dlna.busy,dlna.sessionID == nil,!player.isExternalPlaybackActive,
              !inFullScreen || customScreen != nil,
              !controlsLocked,!interacting,dragPreview == nil,onlineSeek == nil,
              !storySwitching,storyPrompt == nil,error == nil,recoveryHint == nil,reportedDenial == nil,
              seat.floating == nil,UIApplication.shared.applicationState == .active,
              let library,!library.privacy.locked,!library.showLogin,library.activeVideo === self,
              historyScope == library.historyScope,owner == library.account?.id,
              UserDefaults.standard.object(forKey:"weakPlaybackPrompt") as? Bool != false else { return false }
        // Do not offer a manual downgrade while an eligible automatic
        // session is handling the same shortage. The prompt remains the
        // fallback for a fixed source or a stream without usable ranges.
        if automaticVideo?.handlingStarvation == true { return false }
        return quality > 0 && currentVideo?.id == quality
    }
    private var weakChoices:[Int] {
        guard let streams else { return [] }
        return AdaptiveVideoPolicy.WeakRoute.choices(streams,current:quality,codecs:codecs,
                                                      rejected:automaticVideo?.rejected)
    }
    private func weakIdentity() -> AdaptiveVideoPolicy.WeakRoute? {
        guard let source,let pair = logPair,let historyScope,let streams,
              let path = weakMonitor?.currentPath,path.status == .satisfied else { return nil }
        let scope = WeakPlayback.Scope(session:iteration,media:source.key,quality:quality,
            link:path.usesInterfaceType(.cellular) ? .cellular : .wifi)
        return .init(scope:scope,account:historyScope,pair:pair,response:streams.response,
                     output:outputRevision,language:language,audioRequest:audioRequest,
                     audioID:currentAudio?.id,mode:effectiveVideoMode)
    }
    private func stopWeakPlayback() {
        weakMonitor?.cancel()
        weakMonitor = nil
        weakRoute = nil
        weakTracker = WeakPlayback()
        if weakOffer != nil { weakOffer = nil }
    }
    private func suspendWeakPlayback(seek:Bool = false) {
        weakTracker.transition(weakNow,seek:seek)
        if weakOffer != nil { weakOffer = nil }
    }
    private func learnWeakPlayback(_ outcome:WeakPlayback.Outcome) {
        guard let scope = weakRoute?.scope else { return }
        weakLearning.record(outcome,now:Date().timeIntervalSince1970)
        if !UserDefaults.standard.bool(forKey:"privateMode") { weakLearning.save(scope.link) }
        weakOffer = nil
        if outcome == .recovered { weakTracker = WeakPlayback() }
        else { weakTracker.dismiss() }
    }
    private func checkWeakPlayback(_ main:AVPlayerItem) {
        guard weakAllowed else {
            if weakMonitor != nil { suspendWeakPlayback(seek:pendingSeek != nil || dragPreview != nil) }
            return
        }
        guard let lower = WeakPlayback.lower(quality,weakChoices) else {
            if weakMonitor != nil { stopWeakPlayback() }
            return
        }
        if weakMonitor == nil {
            let monitor = NWPathMonitor()
            weakMonitor = monitor
            monitor.start(queue:DispatchQueue.global(qos:.utility))
        }
        guard let route = weakIdentity() else { suspendWeakPlayback(); return }
        if weakRoute != route {
            if weakRoute?.scope.link != route.scope.link || weakRoute?.account != route.account {
                weakLearning = .load(route.scope.link)
            }
            weakRoute = route
            weakTracker = WeakPlayback()
            suspendWeakPlayback()
        }
        guard !weakTracker.dismissed else { return }
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard main.status == .readyToPlay,waiting || player.timeControlStatus == .playing else {
            suspendWeakPlayback()
            return
        }
        let now = weakNow
        let reason = weakTracker.sample(now,waiting:waiting,forward:waiting ? Self.forward(main) : 0,
                                        learning:weakLearning)
        if let offer = weakOffer {
            if offer.quality != lower { weakOffer = nil }
            else if weakTracker.recovered(now) { learnWeakPlayback(.recovered) }
        } else if let reason,weakLearning.cooldown <= Date().timeIntervalSince1970 {
            weakOffer = WeakPlayback.Offer(scope:route.scope,quality:lower,reason:reason)
        }
    }
    func answerWeakOffer(_ offer:WeakPlayback.Offer,accept:Bool) {
        guard offer == weakOffer else { return }
        guard weakAllowed,let route = weakRoute,route == weakIdentity(),
              offer.valid(route.scope,choices:weakChoices),player.timeControlStatus != .paused else {
            suspendWeakPlayback()
            return
        }
        if accept {
            changeQuality(offer.quality,lock:effectiveVideoMode.cap == nil,receiver:nil,accepting:offer)
        } else { learnWeakPlayback(.dismissed) }
    }

    private func switchStalledTrack(_ main:AVPlayerItem) -> Bool {
        guard !usingProjection,!offline,!live,streams != nil,!storySwitching,storyPrompt == nil,!changingLanguage,
              owner == library?.account?.id else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let mainSound = audioOnly && !audioHosts.isEmpty
        let mainCandidates = mainSound ? audioHosts.count : videoHosts.count
        let active = requestedPlay && !queuedAudioPause && !sleepDeadlinePassed &&
            (player.timeControlStatus != .paused || main.status == .unknown)
        if mainDeadline.expired(now:now,time:player.currentTime().seconds,wantsPlay:active) {
            return scheduleSwitch(main,video:true,deadline:true)
        }
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate || main.status == .unknown || main.isPlaybackBufferEmpty
        // Give a functioning adaptive ladder the first chance to step
        // down. The longer hard deadline above still protects a hung item.
        let adaptive = waiting && active && hasAdaptiveChoices && canAdaptVideo(main) &&
            (automaticVideo?.network.currentPath.status == .satisfied)
        let videoRetry = videoWatch.check(now:now,waiting:waiting,wantsPlay:active,
                                          advanced:!waiting && player.timeControlStatus == .playing,
                                          forward:waiting && active ? Self.forward(main) : 0,
                                          hasAlternative:mainCandidates > 1 && stallPath.connected != false,
                                          rendered:mainSound ? nil : firstFrame,
                                          adaptive:adaptive)
        if videoRetry { return scheduleSwitch(main,video:true) }
        if let audio = sound.currentItem {
            // A deliberately held companion is not a failed audio transfer.
            // The separate audio deadline resumes once the video seek settles.
            guard active,PlaybackStallPath.companionExpected(mainRunning:player.timeControlStatus == .playing,
                pictureSeeking:pendingSeek != nil,pictureEmpty:main.isPlaybackBufferEmpty,
                position:player.currentTime().seconds,offset:syncOffset) else {
                audioWatch.interrupt()
                soundDeadline.interrupt()
                return false
            }
            let progress = companionOutput(audio)
            let stalled = progress == .buffering
            let playingMain = !waiting
            let audioRetry = audioWatch.check(now:now,waiting:stalled,wantsPlay:playingMain,
                                              advanced:progress == .rendering,
                                              forward:stalled && playingMain ? Self.forward(audio) : 0,
                                              hasAlternative:audioHosts.count > 1 && stallPath.connected != false)
            let expired = soundDeadline.expired(now:now,time:sound.currentTime().seconds,
                                                wantsPlay:playingMain,rendering:progress == .rendering)
            if audioRetry || expired {
                return scheduleSwitch(main,video:false,deadline:expired,alignment:progress == .aligning)
            }
        }
        return false
    }

    // Capture the same output kind that initiated recovery. An advancing
    // clock is insufficient for a missing picture or an unselected track.
    private func stillNeedsOutput(_ item:AVPlayerItem,video:Bool,host:AVPlayerViewController?) -> Bool {
        guard pendingSeek == nil,!inPictureInPicture,!requestingPicture,
              !player.isExternalPlaybackActive,!storySwitching,storyPrompt == nil else { return false }
        if !video || audioOnly {
            return audioSeek == nil && player.timeControlStatus == .playing && item.status == .readyToPlay &&
                !item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
        }
        guard let host,host === display,host.player == nil || host.player === player,
              let view = host.viewIfLoaded,!view.isHidden,view.bounds.width > 1,view.bounds.height > 1,
              view.window?.windowScene?.activationState == .foregroundActive else { return false }
        let size = item.presentationSize
        return host.player == nil || !host.isReadyForDisplay || size.width <= 0 || size.height <= 0
    }
    private func stillBuffering(_ item:AVPlayerItem,main:AVPlayerItem,video:Bool) -> Bool {
        let affected = video ? player : sound
        let waiting = affected.timeControlStatus == .waitingToPlayAtSpecifiedRate ||
            item.status == .unknown || item.isPlaybackBufferEmpty
        let wants = requestedPlay && (player.timeControlStatus != .paused || main.status == .unknown)
        let forward = Self.forward(item)
        if !video {
            let pictureRuns = player.timeControlStatus == .playing && !main.isPlaybackBufferEmpty
            return audioSeek == nil && pictureRuns &&
                audioWatch.stillStalled(waiting:waiting,wantsPlay:wants,forward:forward,adaptive:false)
        }
        let adaptive = hasAdaptiveChoices && canAdaptVideo(main) && automaticVideo?.network.currentPath.status == .satisfied
        return videoWatch.stillStalled(waiting:waiting,wantsPlay:wants,forward:forward,
                                       adaptive:adaptive,rendered:!audioOnly && firstFrame)
    }

    // Finish the polling turn before replacing a player with a pending seek.
    // The new item must not inherit the stalled asset's loading queue or clock.
    private func scheduleSwitch(_ main:AVPlayerItem,video:Bool,outputMissing:Bool = false,
                                deadline:Bool = false,alignment:Bool = false) -> Bool {
        // Do not replace the playing pair beneath a pending route or tier.
        // Hard deadlines and AVPlayer failures must still be able to recover.
        guard !bulletScrubbing,dragPreview == nil,choosingCDN == nil,!queuedAudioPause,!sleepDeadlinePassed,
              deadline || (!preparingSelection && pendingSeek == nil) else { return false }
        let observed = recoverySelection.revision
        let scrub = bulletScrubRevision
        let probe = stallProbe
        let path = probe?.currentPath
        let networkRevision = stallPath.revision
        let primary = player,secondaryPlayer = sound
        let host = display
        let scope = historyScope
        let token = iteration
        let previousAudio = sound.currentItem
        let intended = requestedPlay
        let seek = seekRevision
        let pair = failurePair,output = outputRevision
        let command = castReturnIntent
        let before = (video ? player : sound).currentTime().seconds
        Task { @MainActor [weak self,weak host] in
            guard let item = video ? main : previousAudio else { return }
            let picture = await Self.mediaStatus(main)
            let secondary = await Self.mediaStatus(previousAudio)
            let revision = await Service.shared.playbackRevision
            let videoStatus = picture.code,audioStatus = secondary.code
            guard let self,self.iteration == token,self.ready,self.failurePair == pair,
                  self.player === primary,self.sound === secondaryPlayer,
                  self.player.currentItem === main,self.sound.currentItem === previousAudio,
                  !self.stopForRefusal(videoStatus:videoStatus,audioStatus:audioStatus) else { return }
            let status = video ? videoStatus : audioStatus
            let affected = video ? self.player : self.sound
            let playerError = (item.error ?? affected.error) as NSError?
            let failed = affected.status == .failed || item.status == .failed || playerError != nil
            let recovered = !alignment && PlaybackCDN.recoveredWhileReadingLog(before:before,after:affected.currentTime().seconds,
                playing:affected.timeControlStatus == .playing,bufferEmpty:item.isPlaybackBufferEmpty,
                seeking:self.pendingSeek != nil || (!video && self.audioSeek != nil),outputMissing:outputMissing,
                failed:failed)
            let paused = intended && (!self.requestedPlay ||
                (main.status == .readyToPlay && self.player.timeControlStatus == .paused))
            let companionHeld = !video && !PlaybackStallPath.companionExpected(
                mainRunning:self.player.timeControlStatus == .playing,pictureSeeking:self.pendingSeek != nil,
                pictureEmpty:main.isPlaybackBufferEmpty,position:self.player.currentTime().seconds,offset:self.syncOffset)
            let samePath = self.stallProbe === probe && path == probe?.currentPath
            let noLongerStalled:Bool
            if failed { noLongerStalled = false }
            else if outputMissing { noLongerStalled = !self.stillNeedsOutput(item,video:video,host:host) }
            else if companionHeld { noLongerStalled = true }
            else if alignment {
                // A late seek completion or preroll can resolve the skew
                // while AVFoundation is retrieving its error log.
                noLongerStalled = self.companionOutput(item) != .aligning || self.player.isExternalPlaybackActive
            }
            else if deadline { noLongerStalled = false }
            else { noLongerStalled = !self.stillBuffering(item,main:main,video:video) }
            if self.owner != self.library?.account?.id || SourceRecovery.classify(status:status,error:playerError) == .denied {
                self.handleFailure(video:video,sound:!video,error:playerError,status:status)
            } else if !self.recoverySelection.permitsRetry(observed:observed,failed:failed) ||
                      scope != self.historyScope || scope != self.library?.historyScope ||
                      self.choosingCDN != nil || self.bulletScrubbing || self.dragPreview != nil ||
                      self.bulletScrubRevision != scrub || noLongerStalled ||
                      (!failed && !self.stallPath.accepts(networkRevision,samePath:samePath,outputMissing:outputMissing)) ||
                      paused || self.queuedAudioPause || self.sleepDeadlinePassed || recovered ||
                      self.seekRevision != seek || self.interruption.active ||
                      self.outputRevision != output || self.castReturnIntent != command || self.displacedIntent != nil ||
                      self.audioHandoff != nil || self.usingProjection || self.dlna.active || self.dlna.busy ||
                      self.changingLanguage || self.partSelection != nil || self.library?.privacy.locked != false {
                // Never let the old sample undo a later local or system command.
                self.watchPlayback(main)
            } else {
                if self.usesEditedSource { self.restoreEditedSource(failed:true); return }
                self.samplePosition()
                self.retainSwitchPosition()
                if self.restorePreviousPart(revision:revision,picture:picture,secondary:secondary) { return }
                let localOutput = outputMissing || alignment
                let localDecoder = SourceRecovery.localDecoder(Self.decoderFailed(playerError),status:status,error:playerError)
                if !localDecoder,status != 403,
                   self.reopenWarmPair(video:video,sound:!video,status:status,network:!localOutput) { return }
                // A missing layer or disabled audio track is not a failed
                // network transfer. Do not cool a healthy host on that basis.
                if !localDecoder,(!localOutput || status != 0 || failed),
                   self.rememberMissing(main:video ? picture : nil,separate:video ? nil : secondary) { return }
                if self.restoreVoiceIfNeeded(video:video,soundFailed:!video,revision:revision,
                    videoStatus:videoStatus,audioStatus:audioStatus) { return }
                if localDecoder {
                    self.handleFailure(video:video,sound:!video,error:playerError,status:status)
                    return
                }
                if !localOutput,status != 403,let key = self.source?.key,let scope = self.historyScope,
                   scope == self.library?.historyScope {
                    let audio = !video || (self.audioOnly && !self.audioHosts.isEmpty)
                    let url = audio ? self.audioHosts.first : self.videoHosts.first
                    if (item.asset as? AVURLAsset)?.playbackAddress == url {
                        self.missingMedia.begin(part:key,session:scope.session)
                        self.missingMedia.stalled(url,audio:audio)
                    }
                }
                guard !self.retryMedia(video:video,sound:!video) else { return }
                // Losing output on a running timeline is not a URL timeout.
                let message = alignment ? "独立音轨无法与画面同步，请重试" :
                    (video ? "视频没有显示画面，请重试" : "未能输出声音，请重试")
                let fallback:NSError = localOutput
                    ? Failure(message) as NSError
                    : URLError(.timedOut) as NSError
                self.handleFailure(video:video,sound:!video,error:playerError ?? fallback,status:status)
            }
        }
        return true
    }
    private func canKeepMirrorAudio(_ replacement:[URL]) -> Bool {
        guard !audioOnly,!live,!offline,!compatible,!usingProjection,!player.isExternalPlaybackActive,
              !inPictureInPicture,!requestingPicture,!interruption.active,displacedIntent == nil,
              !dlna.active,!dlna.busy,!storySwitching,!changingLanguage,!checkingMP4,
              let library,library.activeVideo === self,library.account?.id == owner,
              historyScope == library.historyScope,!library.privacy.locked,!library.showLogin,
              audioHandoff == nil,audioSwitch.pending == nil,audioSeek == nil,pendingSeek == nil,
              reportedDenial == nil,error == nil,let streams,streams.isDash,
              let currentAudio,streams.sounds.contains(currentAudio),
              let other = sound.currentItem,other !== warmSound,other.status == .readyToPlay,
              sound.status == .readyToPlay,sound.error == nil,other.error == nil,
              !other.isPlaybackBufferEmpty,sound.timeControlStatus != .waitingToPlayAtSpecifiedRate else { return false }
        return PlaybackCDN.keepSound(currentAudio,installed:(other.asset as? AVURLAsset)?.playbackAddress,
            active:audioHosts,replacement:replacement,eligible:missingMedia.alternatives(currentAudio.track.urls),
            now:Date.now.timeIntervalSince1970)
    }

    private func discardFailedPlayers(retainingSound:Bool = false) {
        vibration.pause()
        clearFailureObservers(retainingSound:retainingSound)
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        finishToken = nil
        pendingSeek = nil; audioSeek = nil
        for previous in [player,sound] {
            previous.pause()
            previous.currentItem?.cancelPendingSeeks()
            previous.cancelPendingPrerolls()
            if !retainingSound || previous !== sound { previous.replaceCurrentItem(with:nil) }
        }
        cancelBluetoothResume()
        player = AVPlayer()
        if !retainingSound { sound = AVPlayer() }
        applyExitBehavior(.read())
        player.defaultRate = rate
        sound.defaultRate = rate
        adjustVolume(0)
    }

    // Use the remaining URLs for the affected track before trying a different codec.
    private func retryMedia(video:Bool,sound:Bool,skipAudioMirrors:Bool = false) -> Bool {
        guard !offline,!live,!videoHosts.isEmpty else { return false }
        let mainIsAudio = audioOnly && !audioHosts.isEmpty
        let nextAudio = sound || (mainIsAudio && video)
        let nextVideo = video && !mainIsAudio
        let now = Date.now.timeIntervalSince1970
        let uptime = ProcessInfo.processInfo.systemUptime
        guard let source,let historyScope,historyScope == library?.historyScope,
              owner == library?.account?.id,library?.privacy.locked == false,
              let plan = PlaybackTrackRetry(video:nextVideo,audio:nextAudio,picture:videoHosts,
                  sound:audioHosts,variants:backupVariants,current:currentAudio,options:audioOptions,
                  skipAudioMirrors:skipAudioMirrors,recovery:audioRecovery,missing:missingMedia,
                  eligible:{ url in
                      #if DEBUG && targetEnvironment(simulator)
                      if testingMedia,url.absoluteString.hasPrefix(SampleTransfer.origin) { return true }
                      #endif
                      return PlaybackCDN.allowed(url,now:now,trackRetry:true) &&
                          !cdnHealth.cooling(url,item:source.key,session:historyScope.session,now:uptime)
                  }) else { return false }
        if let variant = plan.variant {
            let candidate = backupVariants[variant]
            backupVariants.removeFirst(variant + 1)
            if let change = qualitySwitch.pending,change.target == currentVideo {
                qualitySwitch.retarget(candidate,for:change.id)
                if let requested = pendingCodec,requested != VideoCodec.family(candidate.codec) {
                    if let previousCodecs { codecs = previousCodecs }
                    pendingManualQuality = nil
                    pendingCodec = nil
                    codecHint = "\(requested.title) 线路不可用，正在尝试其他编码"
                }
            }
            currentVideo = candidate
        }
        if let ordinary = plan.ordinary {
            if let change = audioSwitch.pending,
               change.target == AudioChoiceState(request:audioRequest,sound:currentAudio) {
                audioSwitch.retarget(.init(request:audioRequest,sound:ordinary),for:change.id)
                // An automatic downgrade is not the user's new route preference.
                manualSound = nil
            }
            currentAudio = ordinary
            audioHint = (plan.recovery.losslessDecoderFallback ? "Hi-Res 解码失败，暂用 " : "音轨加载失败，暂用 ") + ordinary.label
        }
        audioRecovery = plan.recovery
        recordRecovery(nextVideo && nextAudio ? .both : nextVideo ? .video : .audio)
        let fallbackMessage = plan.ordinary.map {
            (plan.recovery.losslessDecoderFallback ? "Hi-Res 解码失败，已临时切换至 " : "已改用 ") + $0.label
        }
        videoHosts = plan.picture
        audioHosts = plan.sound
        if nextAudio,!nextVideo,!audioOnly,let url = audioHosts.first,
           let main = player.currentItem,main.status != .failed,player.status != .failed {
            let suspended = !ready
            ready = true; busy = false
            recoveryHint = "正在更换音频线路"
            replaceAudio(url,main:main)
            if suspended { resumeAfterSoundReplacement() }
            awaitCDNOutput(fallbackMessage ?? "音频线路已切换，播放已恢复",recovery:true)
            return true
        }
        let keepSound = nextVideo && !nextAudio && canKeepMirrorAudio(audioHosts)
        discardFailedPlayers(retainingSound:keepSound)
        recoveryHint = nextVideo ? "正在更换视频线路" : "正在更换音频线路"
        install(video:videoHosts[0],audio:audioHosts.first,jump:requestedTime,autoplay:requestedPlay,
                retainingSound:keepSound)
        let label = nextVideo && nextAudio ? "音视频" : nextVideo ? "视频" : "音频"
        awaitCDNOutput(fallbackMessage ?? (label + "线路已切换，播放已恢复"),recovery:true)
        return true
    }

    private func changeAudio(_ request:Int,automatic:Bool) {
        guard !usesEditedSource else { return }
        guard ready || awaitingSound,owner == library?.account?.id,!usingProjection,!compatible,!checkingMP4,!storySwitching, !changingLanguage,
              (request == Pai.autoAudio && ordinaryAudio) || audioOptions.contains(where:{ $0.id == request }),
              automatic ? partPhase.mayChangeTracks : allowPartTrackChange() else { return }
        selectionChanged()
        audioRecovery = AudioRecovery()
        guard let streams else { return }
        let resetSpeed = !automatic && !ordinaryAudio && rate > Pai.premiumAudioSpeed &&
            audioOptions.contains { $0.id == request && $0.kind != .standard }
        let choice = streams.selection(request,rate:resetSpeed ? 1 : rate)
        guard choice.sound != nil else { return }
        samplePosition()
        let from = AudioChoiceState(request:audioRequest,sound:currentAudio)
        let to = AudioChoiceState(request:request,sound:choice.sound)
        audioSwitch.begin(from:from,to:to,position:requestedTime,autoplay:requestedPlay || player.rate > 0 || buffering)
        manualSound = nil
        if !automatic,let id = audioSwitch.pending?.id { manualSound = routeAudio.choice(id) }
        audioRequest = request
        // applyRate calls refreshAudio. Set the new request first so there
        // is no intermediate install of the old premium track at 1x.
        if resetSpeed { selectRate(1,store:false) }
        else { refreshAudio() }
    }

    private var pendingRateAudio = false
    // Keep the video and its clock running while changing only the separate DASH sound.
    private func refreshAudio() {
        guard !usesEditedSource else { return }
        guard ready || awaitingSound,!usingProjection,let streams,let video = videoHosts.first,!offline,!live else { return }
        let choice = streams.selection(audioRequest,rate:rate)
        if !awaitingSound && (!partPhase.mayChangeTracks || pendingSeek != nil ||
           qualitySwitch.pending != nil || confirmingLanguage) {
            // Replacing just the sound during an exact seek would revoke
            // the pair that owns its completion. Coalesce holds and releases.
            pendingRateAudio = choice.sound != currentAudio || audioHint != audioMessage(choice)
            return
        }
        pendingRateAudio = false
        if let chosen = choice.sound,audioRecovery.failed.contains(chosen.id),currentAudio != nil { return }
        if let pending = audioSwitch.pending,pending.target.request == audioRequest,let next = choice.sound {
            audioSwitch.retarget(.init(request:audioRequest,sound:next),for:pending.id)
        }
        if let track = currentVideo,awaitingSound || streams.needsSound(choice,listen:audioOnly) {
            samplePosition()
            install(track:track,streams:streams,jump:requestedTime,autoplay:requestedPlay)
            return
        }
        audioHint = audioMessage(choice)
        guard let next = choice.sound, currentAudio != next else { return }
        let resume = trackChangePlayIntent
        currentAudio = next
        audioHosts = routeOrder(next.track.urls,preferred:chosenMirrors?.audio,audio:true)
        if audioOnly || !ready {
            install(video:video,audio:audioHosts.first,jump:clock,autoplay:resume)
        } else if let main = player.currentItem,let url = audioHosts.first {
            replaceAudio(url,main:main)
        }
    }

    private func resumeAfterSoundReplacement() {
        if queuedAudioPause { pause(); return }
        guard requestedPlay,ready,!interruption.active,audioHandoff == nil,displacedIntent == nil,
              !dlna.active,!dlna.busy,!usingProjection,!player.isExternalPlaybackActive,
              let library,ownsMute(library),!library.privacy.locked,!expireSleepTimer() else { return }
        player.playImmediately(atRate:rate)
    }
    // Preserve AVKit's surface and the video decoder when only sound failed.
    private func replaceAudio(_ url:URL,main:AVPlayerItem,prepared:AVPlayerItem? = nil) {
        interruptedReturn = nil
        retryPoint = nil
        suspendWeakPlayback()
        resetStallNotice()
        clearFailureObservers()
        audioSeek = nil
        audioWatch = StallWatch()
        soundDeadline = PlaybackDeadline()
        trackWatch = AudioTrackWatch()
        sound.pause()
        sound.currentItem?.cancelPendingSeeks()
        sound.cancelPendingPrerolls()
        sound.replaceCurrentItem(with:nil)
        cancelBluetoothResume()
        sound = AVPlayer()
        applyExitBehavior(.read())
        player.allowsExternalPlayback = false
        sound.allowsExternalPlayback = false
        sound.isMuted = player.isMuted
        sound.volume = player.volume
        sound.defaultRate = rate
        if streams?.isDash == true {
            PlaybackMediaTransfer.shared.tracks(video:audioOnly ? 0 : currentVideo?.bandwidth ?? 0,
                                                 audio:currentAudio?.track.bandwidth ?? 0)
        }
        let item = prepared ?? asset(url,voice:true)
        item.audioTimePitchAlgorithm = .spectral
        sound.replaceCurrentItem(with:item)
        monitorFailure(main,audio:false)
        monitorFailure(item,audio:true)
        syncToPicture()
        // If the prior monitor stopped to inspect a stall, it belongs to
        // the old audio item and cannot resume after the identity check.
        watchPlayback(main)
    }

    var voiceMenu:AdaptiveVideoPolicy.VoiceMenu? {
        guard !usesEditedSource else { return nil }
        guard !live,!offline,!compatible,!usingProjection,source?.episode == 0,
              let pair = logPair,let response = streams?.response else { return nil }
        return .init(visit:iteration,response:response,pair:pair,output:trackOutput,pending:languageTicket)
    }

    private struct VoiceReturn {
        let menu:AdaptiveVideoPolicy.VoiceMenu
        let scope:HistoryScope
        let revision:Int
        let item:String
        let previous:Streams
        let languages:[Translation]
        let video:Streams.Track
        let sound:Streams.Sound
        let picture,audio:[URL]
        let request,previousRequest:Int
        let listening:Bool
        let keptPicture:Bool
        var position:Double
    }
    private var voiceReturn:VoiceReturn?

    private struct VoicePlan {
        let mode:AdaptiveVideoPolicy.Mode
        let track:Streams.Track
        let request:Int
        let choice:Streams.AudioChoice
        let routes:AdaptiveVideoPolicy.VoiceRoutes
    }
    // Never use the permissive final retry from routeOrder while the
    // existing pair can still play. A changed output or account cancels
    // the whole request through the issuing menu's identity.
    private func voicePlan(_ streams:Streams,previous:Set<URL>,skipped:MissingMediaFiles,
                           item:String,scope:HistoryScope,saving:Bool) throws -> VoicePlan? {
        let mode = effectiveVideoMode
        let target = AdaptiveVideoPolicy.VoiceDirectory.target(mode:mode,current:quality,saving:saving)
        guard let track = mode.replacing(streams,current:target,saving:saving,codecs:codecs),
              !saving || mode.locked != nil || track.id <= 32 else {
            throw Failure("所选配音不支持当前画质，已保留原音轨")
        }
        let request = AdaptiveVideoPolicy.VoiceDirectory.audioRequest(audioRequest,session:routeAudio,
            enabled:UserDefaults.standard.bool(forKey:PlayerRouteAudioPolicy.key),streams:streams)
        let choice = streams.selection(request,rate:rate)
        guard let next = choice.sound else { throw Failure("当前音质或倍速没有可用配音，已保留原音轨") }
        let uptime = ProcessInfo.processInfo.systemUptime
        func eligible(_ urls:[URL],audio:Bool) -> [URL] {
            let preferred = audio ? chosenMirrors?.audio : chosenMirrors?.video
            let ordered = routeOrder(urls,preferred:preferred,audio:audio)
            let remaining = missingMedia.remaining(ordered,audio:audio)
            return skipped.remaining(remaining,audio:audio).filter {
                !cdnHealth.cooling($0,item:item,session:scope.session,now:uptime)
            }
        }
        let decision = AdaptiveVideoPolicy.VoiceRoutes.resolve(video:eligible(track.urls,audio:false),
            audio:eligible(next.track.urls,audio:true),previous:previous,now:Date.now.timeIntervalSince1970)
        switch decision {
        case .expired:return nil
        case .unchanged:throw Failure("平台返回了原来的音轨，未切换配音")
        case .unavailable:throw Failure("所选配音暂无可用线路，已保留原音轨")
        case .prepare(let routes):return .init(mode:mode,track:track,request:request,choice:choice,routes:routes)
        }
    }

    func changeLanguage(_ value:String,menu:AdaptiveVideoPolicy.VoiceMenu) {
        guard voiceMenu == menu,allowPartTrackChange() else { return }
        switch menu.tap(value,selected:language,requested:requestedLanguage,available:languages) {
        case .ignore:return
        case .cancel:cancelLanguageRequest(); return
        case .load:break
        }
        guard !checkingMP4,let item = source,let previous = streams,ready,!busy,!storySwitching,
              storyPrompt == nil,!dlna.busy,!dlna.active,canStartTrackChange,
              !player.isExternalPlaybackActive,reportedDenial == nil,error == nil,
              let library,library.account?.id == owner,!library.privacy.locked,!library.showLogin,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let listening = audioOnly
        selectionChanged()
        cancelTierRequest()
        cancelUpgrade()
        cancelLanguageRequest()
        let ticket = UUID()
        languageTicket = ticket
        requestedLanguage = value
        voiceStage = "连接配音服务"
        automaticVideo?.interrupt()
        languageWork = Task { [weak self] in
            var standby:VideoQualityStandby?
            defer {
                standby?.stop()
                if let self,self.languageTicket == ticket {
                    self.requestedLanguage = nil
                    self.voiceStage = nil
                    self.languageWork = nil
                    self.languageTicket = nil
                }
            }
            func current(_ player:Transport) -> Bool {
                !Task.isCancelled && player.languageTicket == ticket && player.iteration == menu.visit &&
                    player.failurePair == menu.pair && player.ownsTrackOutput(menu.output) &&
                    player.source?.key == item.key && player.streams?.response == menu.response &&
                    player.owner == library.account?.id && player.historyScope == scope &&
                    scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
                    !library.privacy.locked && !library.showLogin && player.audioOnly == listening &&
                    (listening ? library.listener === player : library.activeVideo === player) &&
                    player.ready && !player.busy && player.storyPrompt == nil && !player.storySwitching &&
                    !player.dlna.busy && !player.dlna.active && !player.usingProjection &&
                    !player.interruption.active && player.displacedIntent == nil &&
                    !player.requestingPicture && !player.inPictureInPicture &&
                    !player.player.isExternalPlaybackActive && player.error == nil &&
                    player.reportedDenial == nil && player.requestedLanguage == value
            }
            do {
                let revision = await Service.shared.playbackRevision
                guard let self,current(self) else { return }
                let codecs = VideoCodec.available.subtracting(self.codecs.failed)
                let preference = self.codecs.preference(.playback())
                let vivid = self.hasHDPlaybackAccess
                let load:@Sendable (Int,Int) async throws -> AdaptiveVideoPolicy.VoiceDirectory = { qn,limit in
                    try await withThrowingTaskGroup(of:AdaptiveVideoPolicy.VoiceDirectory.self) { group in
                        group.addTask {
                            try await Service.shared.voiceDirectory(for:item,target:qn,language:value,scope:scope,
                                revision:revision,preference:preference,allowed:codecs,vivid:qn == 129 && vivid)
                        }
                        group.addTask {
                            try await Task.sleep(for:.milliseconds(limit))
                            throw Failure("获取配音地址超时，已保留原音轨")
                        }
                        defer { group.cancelAll() }
                        guard let result = try await group.next() else { throw CancellationError() }
                        return result
                    }
                }
                let probe = NWPathMonitor()
                defer { probe.cancel() }
                _ = await self.startupNetwork(probe)
                guard current(self) else { return }
                func link() -> PlaybackQualityMode.Connection? {
                    let path = probe.currentPath
                    return path.status == .satisfied ? Self.playbackConnection(path) : nil
                }
                var lookup = AdaptiveVideoPolicy.VoiceLookup(began:started)
                var available:AdaptiveVideoPolicy.VoiceDirectory?
                let oldURLs = Set(previous.sounds.flatMap { $0.track.urls })
                var anchor:AdaptiveVideoPolicy.VoicePreparation?
                var preparedURL:URL?
                var skipped = MissingMediaFiles()
                var renewal = SourceRecovery()
                while current(self) {
                    let now = ProcessInfo.processInfo.systemUptime
                    let path = link()
                    let saving = path?.saving(PlaybackQualityMode.saver()) ?? false
                    let qn = AdaptiveVideoPolicy.VoiceDirectory.target(mode:self.effectiveVideoMode,
                                                                      current:self.quality,saving:saving)
                    switch lookup.step(path,target:qn,now:now) {
                    case .expired:throw Failure("配音准备超时，已保留原音轨")
                    case .unstable:throw Failure("网络或省流条件多次变化，请稍后重新选择配音")
                    case .wait:
                        standby?.stop()
                        standby = nil
                        preparedURL = nil
                        if self.voiceStage != "等待网络恢复" { self.voiceStage = "等待网络恢复" }
                        try await Task.sleep(for:.milliseconds(120))
                        continue
                    case .load:
                        standby?.stop()
                        standby = nil
                        preparedURL = nil
                        anchor = nil
                        skipped = MissingMediaFiles()
                        self.voiceStage = available == nil ? "获取配音地址" : "换网后重新获取配音"
                        available = nil
                    case .prepare:break
                    }
                    guard let directory = available else {
                        guard let limit = lookup.remaining(at:now) else { throw Failure("获取配音地址超时") }
                        do {
                            available = try await load(qn,limit)
                        } catch {
                            guard current(self) else { return }
                            if lookup.retry(error as NSError,on:link(),now:ProcessInfo.processInfo.systemUptime) { continue }
                            throw error
                        }
                        guard current(self) else { return }
                        lookup.received(at:ProcessInfo.processInfo.systemUptime)
                        self.voiceStage = "准备配音"
                        continue
                    }
                    if self.canStartTrackChange {
                        var expired = false
                        if let pending = standby,pending.failed,let url = preparedURL {
                            let report = await Self.mediaStatus(pending.diagnosticItem)
                            guard current(self),await Service.shared.playbackRevision == revision,current(self) else { return }
                            let error = pending.preparationError
                            guard SourceRecovery.classify(status:report.code,error:error) == .network,
                                  !Self.decoderFailed(error) else {
                                throw Failure("新配音无法解码或加载，已保留原音轨")
                            }
                            expired = SourceRecovery.expired(status:report.code,video:nil,audio:url,
                                nowMS:Int64(Date.now.timeIntervalSince1970*1000))
                            if !expired {
                                guard report.code != 403 else { throw Failure("新配音请求被拒绝，已保留原音轨") }
                                skipped.stalled(url,audio:true)
                            }
                            standby?.stop()
                            standby = nil
                            preparedURL = nil
                            if !expired { continue }
                        }
                        let updated = directory.streams
                        guard !expired,let plan = try self.voicePlan(updated,previous:oldURLs,skipped:skipped,
                                                                   item:item.key,scope:scope,saving:saving) else {
                            // An expired 403 and an expired preflight share one
                            // refresh. Do not poison the old or reissued CDN.
                            standby?.stop()
                            standby = nil
                            preparedURL = nil
                            guard lookup.remaining(at:ProcessInfo.processInfo.systemUptime) != nil,renewal.renewExpired() else {
                                throw Failure("新配音地址已过期，已保留原音轨")
                            }
                            available = nil
                            self.voiceStage = "刷新过期配音地址"
                            continue
                        }
                        guard let url = plan.routes.audio.first else { throw AdaptiveVideoPolicy.MissingVoice() }
                        self.samplePosition()
                        let position = listening ? self.clock : self.audioTarget(self.clock)
                        if preparedURL != url || anchor?.stale(at:now,position:position,speed:self.rate,
                                seek:self.seekRevision,offset:self.syncOffset) != false {
                            standby?.stop()
                            let sound = self.asset(url,voice:true)
                            sound.audioTimePitchAlgorithm = .spectral
                            standby = VideoQualityStandby(sound)
                            preparedURL = url
                            anchor = .init(start:now,position:position,speed:self.rate,seek:self.seekRevision,offset:self.syncOffset)
                        }
                        if let pending = standby,pending.prepared(near:position,rate:self.rate),pending.hasAudioTrack {
                            guard await Service.shared.playbackRevision == revision,current(self) else { return }
                            self.samplePosition()
                            let target = listening ? self.clock : self.audioTarget(self.clock)
                            let instant = ProcessInfo.processInfo.systemUptime
                            // Re-evaluate the route, speed and permissions after
                            // the actor hop, before detaching the prepared sound.
                            let latest = link()
                            let savingNow = latest?.saving(PlaybackQualityMode.saver()) ?? false
                            let tier = AdaptiveVideoPolicy.VoiceDirectory.target(mode:self.effectiveVideoMode,
                                current:self.quality,saving:savingNow)
                            if self.canStartTrackChange,lookup.permitsInstall(latest,target:tier,now:instant),
                               anchor?.stale(at:instant,position:target,speed:self.rate,seek:self.seekRevision,offset:self.syncOffset) == false,
                               let confirmed = try self.voicePlan(updated,previous:oldURLs,skipped:skipped,
                                                                  item:item.key,scope:scope,saving:savingNow),
                               confirmed.choice.sound == plan.choice.sound,confirmed.routes.audio.first == url,
                               pending.prepared(near:target,rate:self.rate),pending.hasAudioTrack,let prepared = pending.take() {
                                self.commitLanguage(updated,previous:self.streams ?? previous,plan:confirmed,prepared:prepared,
                                                    scope:scope,revision:revision,item:item.key,renewal:renewal)
                                if let tier = directory.backgroundTier,self.streams?.response == updated.response {
                                    self.updateTiers(updated,quality:tier,item:item,scope:scope,revision:revision,
                                                     preference:preference,voice:value)
                                }
                                return
                            }
                        }
                    }
                    try await Task.sleep(for:.milliseconds(60))
                }
            } catch {
                guard let self,current(self) else { return }
                let text = PlaybackLoadIssue.load(error)?.message ?? error.localizedDescription
                self.audioHint = "配音切换失败。\(text)"
            }
        }
    }

    private func commitLanguage(_ updated:Streams,previous:Streams,plan:VoicePlan,
                                prepared:AVPlayerItem,scope:HistoryScope,revision:Int,item:String,renewal:SourceRecovery) {
        let track = plan.track
        guard let next = plan.choice.sound,let main = player.currentItem,!expireSleepTimer(),
              let video = plan.routes.video.first,let url = plan.routes.audio.first,
              (prepared.asset as? AVURLAsset)?.playbackAddress == url,
              !sleepDeadlinePassed,player.status != .failed,main.status != .failed,
              sound.status != .failed,sound.currentItem?.status != .failed else { return }
        let resume = trackChangePlayIntent && !queuedAudioPause
        let anchor = clock
        let oldTrack = currentVideo,oldSound = currentAudio,oldLanguages = languages
        let oldRequest = audioRequest
        let oldVideo = videoHosts,oldAudio = audioHosts
        let picture = AdaptiveVideoPolicy.retainedPicture(previous:oldTrack,selected:track,
            installed:(main.asset as? AVURLAsset)?.playbackAddress,active:oldVideo,
            eligible:plan.routes.video,now:Date.now.timeIntervalSince1970)
        let keep = previous.isDash && !audioOnly && hasSeparateAudio && picture != nil &&
            main.status == .readyToPlay && player.status == .readyToPlay && main.error == nil && player.error == nil
        languageTicket = nil
        requestedLanguage = nil
        voiceStage = nil
        languageWork = nil
        cancelPreheat()
        tierWork?.cancel()
        initialQualityCheck = nil
        recovery = renewal
        streams = updated
        if !audioOnly { subtitles.voiceChanged() }
        if !updated.languages.isEmpty { languages = updated.languages }
        setVideoMode(plan.mode)
        quality = track.id
        currentVideo = track
        videoHosts = plan.routes.video
        backupVariants = codecs.alternatives(updated,after:track)
        currentAudio = next
        audioRequest = plan.request
        routeAudio.handled()
        audioRecovery = AudioRecovery()
        audioHosts = plan.routes.audio
        audioHint = audioMessage(plan.choice)
        if keep,let picture {
            videoHosts = picture
            replaceAudio(url,main:main,prepared:prepared)
        } else {
            // Do not pick the first manifest URL again. It may be expired,
            // cooling or already rejected during this language change.
            install(video:video,audio:url,jump:clock,autoplay:resume,
                    prepared:audioOnly ? prepared : nil,preparedAudio:audioOnly ? nil : prepared)
        }
        confirmingLanguage = true
        // Bind the one-shot return to the newly installed pair, not the menu
        // that initiated the request. A later replacement invalidates it.
        if let oldTrack,let oldSound,previous.isDash,let menu = voiceMenu,
           (!updated.castRestricted || previous.castRestricted),(!updated.clipRestricted || previous.clipRestricted) {
            voiceReturn = .init(menu:menu,scope:scope,revision:revision,item:item,previous:previous,languages:oldLanguages,
                video:oldTrack,sound:oldSound,picture:oldVideo,audio:oldAudio,request:audioRequest,
                previousRequest:oldRequest,listening:audioOnly,keptPicture:keep,position:anchor)
        }
    }

    // Called only after looking at refusals on BOTH items. Never open an
    // unlisted mirror or reconstruct a signed media URL during a rollback.
    private func restoreVoiceIfNeeded(video:Bool,soundFailed:Bool,revision:Int,videoStatus:Int,audioStatus:Int) -> Bool {
        guard confirmingLanguage,let prior = voiceReturn,prior.menu == voiceMenu,ownsTrackOutput(prior.menu.output),
              prior.listening == audioOnly,
              prior.revision == revision,
              VideoPartSwitchPolicy.Opening.permitsReturn(videoStatus:videoStatus,audioStatus:audioStatus),
              let library,!library.privacy.locked,!library.showLogin,owner == library.account?.id,
              (audioOnly ? library.listener === self : library.activeVideo === self),
              historyScope == prior.scope,prior.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              prior.item == source?.key,prior.request == audioRequest,reportedDenial == nil,
              !interruption.active,displacedIntent == nil,!storySwitching,storyPrompt == nil,
              !dlna.active,!dlna.busy,!player.isExternalPlaybackActive,!requestingPicture,!inPictureInPicture,
              !prior.keptPicture || (!video && soundFailed),
              let source,let active = streams,
              qualitySwitch.pending == nil,audioSwitch.pending == nil else { return false }
        let fallback = PlaybackReissue.VoiceFallback(previous:prior.previous,attempted:active)
        let selection = PlaybackReissue.sound(prior.sound,in:prior.previous,request:prior.previousRequest,rate:rate)
        guard let original = selection.sound else { return false }
        // The active media may have been resigned between requests. Do
        // not revive the failed representation by changing only its query.
        var excluded = missingMedia
        if video && !audioOnly { excluded.stalled(videoHosts.first,audio:false) }
        if soundFailed || audioOnly { excluded.stalled(audioHosts.first,audio:true) }
        let now = Date.now.timeIntervalSince1970
        let ordered = original == prior.sound ? prior.audio :
            routeOrder(original.track.urls,preferred:chosenMirrors?.audio,audio:true)
        let routes = fallback.resolve(prior.previous,track:prior.video,sound:original,video:prior.picture,
            audio:ordered,missing:excluded,now:now)
        let picture,audio:[URL]
        switch routes {
        case .ready(let video,let voices):
            picture = video
            audio = voices
        case .expired:
            guard canReturnToLocalTrack,source.kind == .video,source.episode == 0,
                  source.episodeRestriction == nil,source.interactive != true,
                  recovery.renewExpired() else { return false }
            missingMedia = excluded
            refreshSource(source,expired:true,returning:.voice(prior))
            return true
        case .unavailable:return false
        }
        guard let url = audio.first,let mainURL = picture.first else { return false }
        missingMedia = excluded
        voiceReturn = nil
        cancelLanguageRequest()
        let resume = !expireSleepTimer() && requestedPlay && !queuedAudioPause
        streams = prior.previous
        if !audioOnly { subtitles.voiceChanged() }
        languages = prior.languages
        audioRequest = prior.previousRequest
        quality = prior.video.id
        currentVideo = prior.video
        currentAudio = original
        videoHosts = picture
        audioHosts = audio
        backupVariants = codecs.alternatives(prior.previous,after:prior.video)
        audioHint = audioMessage(selection)
        notice = "新配音无法播放，正在恢复之前的音轨"
        audioRecovery = AudioRecovery()
        recoveryHint = nil
        if prior.keptPicture,let main = player.currentItem,main.status == .readyToPlay,
           player.status == .readyToPlay,(main.asset as? AVURLAsset)?.playbackAddress == mainURL {
            let suspended = !ready
            ready = true
            busy = false
            replaceAudio(url,main:main)
            if suspended,resume { resumeAfterSoundReplacement() }
        } else {
            discardFailedPlayers()
            install(video:mainURL,audio:url,jump:requestedTime,autoplay:resume)
        }
        // The fallback gets the same output check but no return of its own.
        confirmingLanguage = true
        return true
    }

    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private(set) var installedPosition:Double?
    @ObservationIgnored private var playCommands = 0
    @ObservationIgnored private var miniDisplay = false
    @ObservationIgnored private var proofVideo:AVPlayerItem?
    @ObservationIgnored private var proofAudio:AVPlayerItem?
    @ObservationIgnored private var proofPosition = 0.0
    @ObservationIgnored private var proofIteration:UUID?
    @ObservationIgnored private var proofLog = ""
    private(set) var miniProof = ""
    private func recordMini(_ name:String) {
        miniProof = name
        let v = player.currentItem?.currentTime().seconds ?? 0
        let a = sound.currentItem?.currentTime().seconds ?? 0
        guard v.isFinite,a.isFinite else { return }
        let vms = Int((v * 1000).rounded()),ams = Int((a * 1000).rounded())
        let session = proofIteration?.uuidString ?? ""
        proofLog += "Mini \(session) \(name) v=\(vms) a=\(ams) plays=\(playCommands)\n"
        try? Data(proofLog.utf8).write(to:FileManager.default.temporaryDirectory.appendingPathComponent("mini-check.txt"),options:.atomic)
    }
    private func inspectMini() {
        guard ProcessInfo.processInfo.arguments.contains("--mini-check"),offline,ready,firstFrame,
              let display,display.viewIfLoaded?.window != nil,display.isReadyForDisplay,display.player === player,
              let main = player.currentItem,let audio = sound.currentItem,
              source?.key == SampleTransfer.sample.key,library?.activeVideo === self,
              miniDisplay ? seat.floating != nil : seat.detail != nil else { return }
        if miniProof.isEmpty {
            guard !miniDisplay,!playing,!requestedPlay,settledPreviewSeek(at:3) else { return }
            proofIteration = iteration
            proofVideo = main
            proofAudio = audio
            recordMini("detail")
            return
        }
        guard proofIteration == iteration,proofVideo === main,proofAudio === audio else { return }
        if miniProof == "back",miniDisplay,hasAdvancingTracks,clock > 4.2 {
            recordMini("playing")
            return
        }
        guard !playing,!requestedPlay,pendingSeek == nil,audioSeek == nil,player.rate == 0,sound.rate == 0 else { return }
        switch miniProof {
        case "detail" where miniDisplay && settledPreviewSeek(at:3): recordMini("float")
        case "float" where miniDisplay && settledPreviewSeek(at:13): recordMini("forward")
        case "forward" where miniDisplay && settledPreviewSeek(at:3): recordMini("back")
        case "playing" where miniDisplay && settledPreviewSeek(at:clock):
            guard abs(audio.currentTime().seconds-audioTarget(main.currentTime().seconds)) <= 0.035 else { return }
            proofPosition = clock
            recordMini("paused")
        case "paused" where !miniDisplay && settledPreviewSeek(at:proofPosition): recordMini("restored")
        case "restored" where miniDisplay && settledPreviewSeek(at:proofPosition): recordMini("again")
        default: break
        }
    }
    #endif
    private func install(video: URL, audio: URL?, jump: Double, autoplay: Bool, prepared:AVPlayerItem? = nil,
                         preparedAudio:AVPlayerItem? = nil,retainingSound:Bool = false,
                         temporary:PlaybackSourceEdit.Links? = nil) {
        editedSource = temporary
        pendingPartReload = nil
        interruptedReturn = nil
        retryPoint = nil
        vibration.pause()
        #if DEBUG && targetEnvironment(simulator)
        installedPosition = jump
        #endif
        awaitingSound = false
        suspendWeakPlayback()
        stage = offline ? "offline" : "media"
        playbackIssues.hide()
        clearFailureObservers(retainingSound:retainingSound)
        videoWatch = StallWatch()
        audioWatch = StallWatch()
        mainDeadline = PlaybackDeadline()
        soundDeadline = PlaybackDeadline()
        watchStallPath()
        resetStallNotice()
        if !live,!audioOnly,player.currentItem != nil,display != nil { waitingForSwitchFrame = true }
        firstFrame = false
        sponsorCompletion = SponsorSkipTransition.Completion()
        resetZoom()
        surfaceWatch = SurfaceWatch()
        trackWatch = AudioTrackWatch()
        audioSeek = nil
        lastCorrection = -Double.infinity
        pendingSeek = nil
        requestedTime = jump
        // The previous item's waiting state must never consume the new item's play command.
        playing = false
        buffering = false
        requestedPlay = autoplay && !interruption.active && !dlna.active && audioHandoff == nil
        error = nil; errorCode = 0; offlineRetry = false
        let session = AVAudioSession.sharedInstance()
        // Preparing an item with autoplay off must not take audio focus.
        // Prepare the mixable category before AVKit can accept a native
        // Play command. Activation belongs to the actual start below.
        if !interruption.active,!dlna.active,!dlna.busy,PlaybackAudioFocus.mixes(),
           let library,ownsMute(library),!library.privacy.locked {
            do { try PlaybackAudioFocus.configure(session,music:audioOnly) }
            catch { notice = "暂时无法与其他应用同时播放，下次播放时将重试" }
        }
        observeOutput(session)
        monitor?.cancel()
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        finishToken = nil
        for previous in [player,sound] {
            previous.pause()
            previous.currentItem?.cancelPendingSeeks()
            previous.cancelPendingPrerolls()
        }
        cancelBluetoothResume()
        let separate = !audioOnly && audio != nil
        player.allowsExternalPlayback = !separate && temporary == nil
        let exit = PlaybackExitBehavior.read()
        applyExitBehavior(exit)
        // Includes a listener queue advancing or resolving after background entry.
        if playbackWindow == .background,
           !sessionExit(exit).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture) {
            requestedPlay = false
        }
        sound.allowsExternalPlayback = false
        if temporary == nil,!offline,!live,!usingProjection,streams?.isDash == true {
            PlaybackMediaTransfer.shared.tracks(video:audioOnly ? 0 : currentVideo?.bandwidth ?? 0,
                                                 audio:currentAudio?.track.bandwidth ?? 0)
        }
        let main = prepared ?? asset(audioOnly ? audio ?? video : video,voice:audioOnly && audio != nil)
        if !separate && !live { main.audioTimePitchAlgorithm = .spectral }
        player.replaceCurrentItem(with: main)
        (display?.parent as? PlayerViewport)?.refreshPlacement()
        // DASH has a video-only main item. AVKit's mute button controls the
        // primary player, so relay its state to the audio player as well.
        player.isMuted = mutedByUser
        sound.isMuted = mutedByUser
        if !retainingSound {
            let separateItem = separate ? preparedAudio ?? audio.map { asset($0,voice:true) } : nil
            separateItem?.audioTimePitchAlgorithm = .spectral
            sound.replaceCurrentItem(with:separateItem)
        }
        monitorFailure(main,audio:false)
        if let audio = sound.currentItem { monitorFailure(audio,audio:true) }
        ready = true
        if let held = portraitPause {
            let installed = portraitPauseOwner
            portraitPause = held.permits(installed,now:.now) ? installed : nil
        }
        if manualAudio != nil {
            let installed = audioHandoffOwner
            manualAudio?.bind(installed)
            if manualAudio?.owner != installed { manualAudio = nil }
        }
        if audioHandoff != nil {
            if let installedOwner = audioHandoffOwner { audioHandoff?.bindFirst(installedOwner) }
            else { cancelAudioHandoff() }
        }
        clock = 0
        if jump > 0 {
            movePlayhead(jump,automatic:false,resumingSource:true,retainingSound:retainingSound)
        } else {
            resumeSponsorSource(at:0)
            if separate && (syncOffset < 0 || retainingSound) { syncToPicture() }
        }
        if !expireSleepTimer() {
            if queuedAudioPause { pause() }
            else if let grant = audioHandoff,grant.authorizedAt != nil { resumeAudioHandoff(grant) }
            else if portraitResumeOnInstall { restorePortraitPlayback(allowed:true) }
            else if requestedPlay { play() }
        }
        updateNowPlaying()
        watchPlayback(main)
    }
    private func watchPlayback(_ main:AVPlayerItem) {
        monitor?.cancel()
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        let token = iteration
        finishToken = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: main, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self,self.iteration == token,self.ready,self.error == nil,self.player.currentItem === main else { return }
                if self.sponsorCompletion.revision == self.seekRevision {
                    guard self.sponsorCompletion.take(self.seekRevision,actual:main.currentTime().seconds,
                                                      duration:self.duration,notification:true) else { return }
                    self.pendingSeek = nil
                } else {
                    let total = main.duration.seconds
                    guard self.sponsorCompletion.permitsLaterEnd(self.seekRevision,actual:main.currentTime().seconds,
                            duration:total.isFinite && total > 0 ? total : self.duration,
                            seeking:self.pendingSeek != nil) else { return }
                }
                self.ended()
            }
        }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.tick() == true else { return }
                let normal = self?.abLoop.isActive == true ? 150 : 160
                let interval = self?.bulletDurationGate.waiting == true ? BulletDurationGate.pollMilliseconds : normal
                try? await Task.sleep(for:.milliseconds(interval))
            }
        }
    }

    private func tick() -> Bool {
        guard let main = player.currentItem else { endParallelRead(); return false }
        publishParallelRead(main)
        sampleIssues()
        followTelevision(main)
        refreshTelevisionRemote()
        if displacedIntent != nil {
            if player.rate != 0 || sound.rate != 0 { pause() }
            return true
        }
        if resumeNotices.origin != nil {
            let preferences = UserDefaults.standard
            if resumeOrigin != resumeNotices.origin || preferences.bool(forKey:"privateMode") ||
               preferences.object(forKey:"remember") as? Bool == false {
                resumeNotices = PlaybackResumeNoticePolicy()
            } else if let origin = resumeOrigin,resumeNotices.target != nil,
                      pendingSeek == nil,audioSeek == nil,ready,firstFrame,!busy,
                      !awaitingPartOutput,partSelection == nil,
                      main.status == .readyToPlay,player.status != .failed,
                      sound.currentItem == nil || sound.currentItem?.status == .readyToPlay {
                resumeNotices.observe(main.currentTime().seconds,ready:true,for:origin)
            }
        }
        let failedVideo = main.status == .failed || player.status == .failed
        let failedAudio = sound.currentItem != nil && (sound.currentItem?.status == .failed || sound.status == .failed)
        if failedVideo || failedAudio {
            let failure = (main.error ?? player.error ?? sound.currentItem?.error ?? sound.error) as NSError?
            recover(video:failedVideo,sound:failedAudio,error:failure)
            return false
        }
        if interruption.active || audioHandoff != nil {
            // AVKit may restore the old rate during an item replacement,
            // PiP return or route change. Silence both tracks before tick
            // can turn that rate into a fresh request to play. Do not call
            // pause() here: only an explicit pause revokes the stored intent.
            if player.rate != 0 || player.timeControlStatus != .paused { player.pause() }
            if sound.rate != 0 || sound.timeControlStatus != .paused { sound.pause() }
            playing = false
            buffering = false
            if countdown != nil { _ = expireSleepTimer() }
            if !interruption.active,let grant = audioHandoff,grant.authorizedAt != nil {
                // An exact online seek can finish between route callbacks.
                // Advance its presentation ticket without requesting play.
                if onlineSeek != nil { observeOnlineSeek(main) }
                resumeAudioHandoff(grant)
                if audioHandoff == nil,televisionRemoteID == nil { updateNowPlaying() }
            }
            return true
        }
        restoreScreenMove(main)
        if onlineSeek != nil { observeOnlineSeek(main) }
        if offline,pendingSeek != nil || audioSeek != nil,
           inspectLocalSeek(main,now:ProcessInfo.processInfo.systemUptime) { return false }
        if inFullScreen || zoomScale > 1.01 || requestedFlip.enabled || displayedFlip.enabled { applyFrame() }
        refreshStereo()
        considerPremiumStart(main)
        observeAutomaticVideo(main)
        checkWeakPlayback(main)
        updateStallNotice(main)
        if inspectOutput(main) || switchStalledTrack(main) { return false }
        // A paused picture may have reached its destination several ticks
        // before audio. Do this before releasing any part or track rollback.
        if player.rate == 0,player.timeControlStatus == .paused {
            if sound.rate != 0 { sound.pause() }
            alignPausedSound()
        } else if player.timeControlStatus == .playing { pausedAlignment.reset() }
        observePartOpening(main)
        if pendingRateAudio,partPhase.mayChangeTracks,!confirmingLanguage,!changingLanguage,
           pendingSeek == nil,audioSeek == nil,qualitySwitch.pending == nil,choosingCDN == nil,
           !interruption.active,displacedIntent == nil,!requestingPicture,!inPictureInPicture,
           !dlna.active,!dlna.busy,!usingProjection,!player.isExternalPlaybackActive {
            pendingRateAudio = false
            let prior = failurePair
            refreshAudio()
            if prior != failurePair { return false }
        }
        syncVibration()
        if live {
            let elapsed = player.currentTime().seconds
            if elapsed.isFinite && elapsed >= 0 { clock = elapsed }
        } else {
            samplePosition()
        }
        if let pending = deferredLoopEnd,!scrubbingTimeline {
            deferredLoopEnd = nil
            if pending.accepts(pair:failurePair,seek:seekRevision,loop:abLoop),tapPlaybackIntent {
                ended()
                return true
            }
        }
        if handleLoopBoundary(ended:false) { return true }
        if previewOwner == nil && !live && !sponsorSegments.isEmpty && pendingSeek == nil && !storySwitching {
            // Keep mute boundaries synchronized with the actual picture,
            // but an automatic skip cannot claim the user's scrub or part.
            let advancing = player.timeControlStatus == .playing && player.rate > 0 &&
                !scrubbingTimeline && partSelection == nil && onlineSeek == nil &&
                !interruption.active && displacedIntent == nil && !queuedAudioPause &&
                !sleepDeadlinePassed && storyPrompt == nil && !usingProjection && !dlna.active && !dlna.busy
            let loop = afterCurrent ? AbLoop() : abLoop
            let step:(skip:SponsorSegment?,marker:SponsorSegment?)?
            if offline {
                step = sponsorCursor.update(clock,rows:sponsorSegments,config:sponsorPlaybackConfig,advancing:advancing,loop:loop)
            } else {
                let now = ProcessInfo.processInfo.systemUptime
                let priorRewind = sponsorCursor.rewindRevision
                step = sponsorCursor.online(clock,now:now,rows:sponsorSegments,config:sponsorPlaybackConfig,
                    advancing:advancing,polling:postLoad.remaining(.polling,now:now) == 0,loop:loop)
                if priorRewind != sponsorCursor.rewindRevision {
                    dismissSponsorSkip()
                    sponsorMarker = nil
                }
            }
            if let step {
                applySponsorMute()
                if let row = step.skip { seekPastSponsor(row,fromPlayback:true) }
                if sponsorMarker != step.marker { sponsorMarker = step.marker }
            }
        }
        let total = main.duration.seconds
        if !live && total.isFinite && total > 0 { duration = total }
        playing = player.rate > 0
        buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if main.status == .readyToPlay,player.timeControlStatus == .paused,
           !AbLoopPolicy.holdingEnd(abLoop,position:clock,duration:duration,deferred:deferredLoopEnd != nil) {
            requestedPlay = false
        }
        if main.status == .readyToPlay,pendingSeek == nil,
           sound.currentItem == nil || sound.currentItem?.status == .readyToPlay {
            let settling = confirmingLanguage || qualitySwitch.pending != nil || audioSwitch.pending != nil
            let local = settling && localOutputReady(main)
            let remote = player.isExternalPlaybackActive || (dlna.active && !requestedPlay && audioSeek == nil)
            if confirmingLanguage,local {
                confirmingLanguage = false
                voiceReturn = nil
            }
            if initialQualityCheck != nil,firstFrame || !requestedPlay { checkInitialQuality() }
            if let track = currentVideo,let change = qualitySwitch.pending,
               qualitySwitch.commit(ifReady:local || remote,current:track) {
                let manual = pendingManualQuality == change.id
                let premium = pendingPremium == change.id && !manual
                pendingManualQuality = nil
                pendingPremium = nil
                automaticVideo?.transition = nil
                if manual { setVideoMode(.manual(track.id)) }
                else if premium,effectiveVideoMode.cap != nil {
                    setVideoMode(.automatic(cap:track.id,explicit:false))
                }
                if change.previous.id != track.id,pendingCodec == nil,logPair != nil,!controlsLocked,
                   !player.isExternalPlaybackActive,!inPictureInPicture,!audioOnly,!storySwitching {
                    let prefix = !manual && (premium || automaticVideo != nil) ? "自动调整至 " : "已切换至 "
                    showFeedback(.message(prefix + (Pai.quality[track.id] ?? String(track.id)),"checkmark.circle"))
                }
                if let codec = pendingCodec,codec == currentCodec {
                    let preference = TrackPreference.saved().prioritizing(codec)
                    UserDefaults.standard.set(preference.first.rawValue,forKey:"firstCodec")
                    UserDefaults.standard.set(preference.second.rawValue,forKey:"secondCodec")
                }
                previousCodecs = nil
                pendingCodec = nil
            }
            if let currentAudio,let id = audioSwitch.pending?.id,
               audioSwitch.commit(ifReady:local || remote,current:AudioChoiceState(request:audioRequest,sound:currentAudio)) {
                if let manual = manualSound,manual.id == id,let library,historyScope == library.historyScope,
                   owner == library.account?.id,!library.privacy.locked,!library.showLogin,
                   (audioOnly ? library.listener === self : library.activeVideo === self),
                   routeAudio.confirm(manual,id:id,value:audioRequest,
                       observed:Self.policyForOutput(AVAudioSession.sharedInstance()),
                       local:local && !remote && !interruption.active && audioHandoff == nil && !usingProjection) {
                    UserDefaults.standard.set(audioRequest,forKey:"lastAudio")
                    if !controlsLocked,!inPictureInPicture,!storySwitching,partSelection == nil,!heldRate.pressing {
                        let message = audioHint ?? "已切换至 " + currentAudio.label
                        showFeedback(.message(message,"waveform"))
                    }
                }
                manualSound = nil
            }
            // A failed or interrupted device transition cannot overwrite the
            // user's last audio preference or restart a disconnected output.
            if applyRoutePreference() { return true }
        }
        settleCDNOutput(main)
        if recoveryHint != nil,cdnReceipt == nil,main.status == .readyToPlay,!buffering {
            let detached = inPictureInPicture || player.isExternalPlaybackActive ||
                UIApplication.shared.applicationState == .background
            // A new main clock can already run while its DASH companion is
            // still buffering. An explicit pause ends the spinner without
            // requiring a moving clock or restarting either track.
            if (!requestedPlay && player.rate == 0) || localOutputReady(main,detachedFrame:detached) {
                recoveryHint = nil
            }
        }
        if player.timeControlStatus == .playing {
            // The native AVKit play button can bypass startPlaying.
            if sleepPausedPlayer == iteration,player.rate > 0 {
                sleepPausedPlayer = nil
                clearSleepPrompt()
            }
            if manualAudio != nil { manualAudio = nil }
            if !requestedPlay { applyAudioFocusPreference() }
            if windowPause.pending { discardWindowPause() }
            if bluetoothResume.pending,library?.privacy.locked != false { pause(); return true }
            // A video clock can start before the new picture or the separate
            // sound reaches the user. Keep that failed attempt out of history.
            if !awaitingPartOutput { hasPlayed = true }
            requestedTime = clock
            requestedPlay = true
            resumeBluetoothIfNeeded() // native AVKit and picture-in-picture controls
            if let current = source,current.episode > 0,let cuts = current.cuts,
               UserDefaults.standard.bool(forKey:"skipOpEd") {
                for cut in cuts {
                    if let end = cut.destination(at:clock,duration:duration,consumed:consumedCuts) {
                        consumedCuts.insert(cut.kind)
                        seek(end)
                        break
                    }
                }
            }
            let observed = player.rate
            if heldRate.locked {
                // A spurious AVKit rate reset must not drop the user's lock
                // or write a temporary speed to normal playback preferences.
                var hold = heldRate
                let correct = requestedPlay && !live && !usingProjection && !interruption.active &&
                    displacedIntent == nil && pendingSeek == nil && audioSeek == nil &&
                    player.currentItem === main && hold.shouldRestore(observed:observed,desired:rate)
                if hold != heldRate { heldRate = hold }
                if correct {
                    player.defaultRate = rate
                    sound.defaultRate = rate
                    if player.rate > 0,player.timeControlStatus == .playing {
                        player.rate = rate
                        if sound.rate > 0,sound.timeControlStatus == .playing { sound.rate = rate }
                        updateNowPlaying()
                    }
                }
            } else if !heldRate.pressing,observed > 0,observed != rate {
                heldRate = HeldRate()
                rate = observed
                sound.defaultRate = rate
                RateChoices.record(rate,explicit:false)
                refreshAudio()
            }
        }
        if player.isMuted != mutedByUser { setUserMute(player.isMuted) }
        else { inheritMute() }
        if let audio = sound.currentItem {
            if sound.isMuted != mutedByUser { sound.isMuted = mutedByUser }
            if sound.volume != player.volume { sound.volume = player.volume }
            let running = player.timeControlStatus == .playing
            let hold = PlaybackSeekPolicy.holdSound(picture:pendingSeek,online:onlineSeek,offline:offline,
                                                     soundSeeking:audioSeek != nil,silent:sound.rate == 0)
            if (!running || hold) && sound.rate != 0 { sound.pause() }
            if running,!hold,main.status == .readyToPlay,audio.status == .readyToPlay {
                let audioTime = sound.currentTime().seconds
                let target = audioTarget(clock)
                let elapsed = ProcessInfo.processInfo.systemUptime-lastCorrection
                let correction = SoundSync.correct(video:target,sound:audioTime,playing:running,rate:rate,elapsed:elapsed)
                let restarting = sound.rate == 0 && SoundSync.alignOnPause(target:target,audio:audioTime,
                    seeking:pendingSeek != nil || audioSeek != nil)
                // Never keep interrupting a network preroll with correction seeks.
                if pendingSeek == nil,audioSeek == nil,sound.timeControlStatus != .waitingToPlayAtSpecifiedRate,
                   correction || restarting {
                    if !alignRunningSound() { alignAudio(to:target) }
                }
                // alignAudio may have started a seek in this very tick.
                if target == 0,syncOffset > 0 {
                    if sound.rate != 0 { sound.pause() }
                } else if sound.rate == 0 {
                    resumeAlignedSound()
                } else if sound.rate != rate,pendingSeek == nil,audioSeek == nil,requestedPlay,
                          !queuedAudioPause,!sleepDeadlinePassed,sound.timeControlStatus == .playing {
                    sound.playImmediately(atRate:rate)
                }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        inspectMini()
        #endif
        if countdown != nil,!expireSleepTimer() { adjustVolume(0) }
        sampleControls()
        updateHeartbeat(flush:false)
        updatePreheat()
        if hasPlayed && abs(Int(clock) - lastSaved) >= 10 { save() }
        let now = ProcessInfo.processInfo.systemUptime
        refreshProjectionRemote()
        if remoteSession != nil,(now - remoteUpdateTime >= 1 || remotePlaying != playing) { updateNowPlaying() }
        if story != nil { updateStory() }
        fetchBullets()
        return true
    }

    func loadStory(_ interaction:Wire,for item:Media) async {
        guard source?.key == item.key, item.interactive == true, story == nil, !offline, !audioOnly else { return }
        let version = interaction["graph_version"].int
        guard version > 0 else {
            storyIssue = interaction.first("error_toast","msg").or("互动剧情信息暂不可用")
            return
        }
        let root = StoryGraph(version:version)
        let token = iteration
        storyIssue = nil
        do {
            let data = try await Service.shared.request(.getInteractEdgeInfo,root.params(bv:item.bv,edge:nil))
            try Task.checkCancellation()
            guard token == iteration,source?.key == item.key,owner == library?.account?.id,
                  historyScope == library?.historyScope,library?.activeVideo === self,
                  story == nil,ready,error == nil else { return }
            story = try root.reading(data,cid:item.cid)
            if storyPresentation.ended,story?.question == nil {
                completeAfterStory()
            } else { updateStory() }
        } catch {
            if token == iteration && !Task.isCancelled { storyIssue = error.localizedDescription }
        }
    }

    func storyUnavailable(for key:String) {
        if source?.key == key, source?.interactive == true, story == nil, !offline {
            storyIssue = "互动剧情加载失败，请稍后重试"
        }
    }

    var canPresentStory:Bool {
        guard ready,!storySwitching,storyPrompt == nil,error == nil,let question = story?.question else { return false }
        return storyPresentation.allows(question,position:clock,automatic:false)
    }
    func presentStory() {
        guard canPresentStory,let question = story?.question else { return }
        storyPresentation.didShow(question)
        storyPrompt = question
        choiceFailure = nil
        resumeAfterQuestion = !storyPresentation.ended && question.pause && (requestedPlay || playing)
        if resumeAfterQuestion { pause() }
        promptPauseVersion = storyPauseVersion
        storyDeadline = question.countdown.map { ProcessInfo.processInfo.systemUptime + $0 }
        storySeconds = question.countdown.map { Int(ceil($0)) }
    }

    private func updateStory() {
        guard !storySwitching, let question = story?.question else { return }
        if storyPresentation.allows(question,position:clock,automatic:true) { presentStory() }
        guard storyPrompt?.id == question.id, let deadline = storyDeadline else { return }
        // A later device pause, sleep timer or interruption cancels only
        // automatic selection. The user can still choose a branch manually.
        guard storyPauseVersion == promptPauseVersion else {
            storyDeadline = nil
            storySeconds = nil
            return
        }
        let remaining = max(0,deadline - ProcessInfo.processInfo.systemUptime)
        let seconds = Int(ceil(remaining))
        if storySeconds != seconds { storySeconds = seconds }
        if remaining <= 0, let option = question.preferred { choose(option,question:question.id) }
    }

    func dismissStory() {
        guard !storySwitching, storyPrompt != nil else { return }
        let resume = resumeAfterQuestion && !playing && !storyPresentation.ended &&
            storyPauseVersion == promptPauseVersion && !interruption.active
        storyPrompt = nil; storyDeadline = nil; storySeconds = nil; resumeAfterQuestion = false; choiceFailure = nil
        if resume && (duration <= 0 || clock < duration - 0.2) { play() }
    }

    func choose(_ choice:StoryChoice,question:UUID) {
        guard !storySwitching, let graph = story, let prompt = storyPrompt, prompt.id == question,
              prompt.choices.contains(choice), let current = source, current.interactive == true, ready,
              !offline,let library,owner == library.account?.id,library.activeVideo === self,
              historyScope == library.historyScope,error == nil,!interruption.active else { return }
        let token = iteration
        let wanted = quality > 0 ? quality : 80
        let voice = language
        let restoreOnFailure = (resumeAfterQuestion && storyPauseVersion == promptPauseVersion) || playing || requestedPlay
        choiceFailure = nil
        storySwitching = true
        storyDeadline = nil; storySeconds = nil
        if playing || requestedPlay { pause() }
        let selectionVersion = storyPauseVersion
        branchWork?.cancel()
        branchWork = Task { [weak self] in
            defer { if let self, self.iteration == token { self.storySwitching = false } }
            do {
                var target = current
                target.cid = choice.cid
                target.progress = 0; target.viewedAt = 0
                let data:Wire
                #if DEBUG && targetEnvironment(simulator)
                if BranchPreview.enabled {
                    data = BranchPreview.destination(choice.edge)
                } else {
                    data = try await Service.shared.request(.getInteractEdgeInfo,graph.params(bv:current.bv,edge:choice.edge))
                }
                #else
                data = try await Service.shared.request(.getInteractEdgeInfo,graph.params(bv:current.bv,edge:choice.edge))
                #endif
                let next = try graph.reading(data,cid:target.cid,via:choice)
                try Task.checkCancellation()
                let replacement:Streams? = target.cid == current.cid ? nil :
                    try await Service.shared.streams(for:target,quality:wanted,language:voice,preference:.playback(),discovering:true)
                try Task.checkCancellation()
                guard let self,self.iteration == token,self.source?.key == current.key,self.storyPrompt?.id == question,
                      self.owner == library.account?.id,self.historyScope == library.historyScope,
                      library.activeVideo === self,self.ready,self.error == nil else { return }
                if let streams = replacement,streams.needsSound(streams.selection(self.audioRequest,rate:self.rate),listen:false) {
                    throw Failure("所选分支暂时没有可播放的音轨")
                }
                // An explicit branch choice resumes an ended or paused video.
                // A newer pause while the request was in flight still wins.
                let resume = !self.expireSleepTimer() && self.storyPauseVersion == selectionVersion &&
                    !self.interruption.active && (UIApplication.shared.applicationState != .background ||
                        self.sessionExit(.read()).background)
                let position = next.playbackPosition(from:current.cid,to:target.cid)
                self.storyPresentation = StoryPresentation()
                self.abLoop = AbLoop()
                self.story = next
                self.storyPrompt = nil
                self.resumeAfterQuestion = false
                self.storyIssue = nil
                if let streams = replacement {
                    self.save()
                    // No delayed track lookup or rollback may reattach the old CID.
                    self.tierWork?.cancel(); self.tierWork = nil
                    self.refreshWork?.cancel(); self.refreshWork = nil
                    self.cancelLanguageRequest()
                    self.mp4Work?.cancel(); self.mp4Work = nil
                    self.checkingMP4 = false
                    self.compatible = false; self.priorStreams = nil; self.priorQuality = 0
                    self.timeoutRecovery.reset(); self.qualitySwitch.reset(); self.audioSwitch.reset()
                    self.pendingManualQuality = nil
                    self.chosenMirrors = nil
                    self.setVideoMode(.preset)
                    self.previousCodecs = nil; self.pendingCodec = nil
                    self.preparedInfo = nil; self.consumedCuts = []
                    self.chapters = []
                    self.clearJumpSuggestion(); self.heat = nil; self.highlights = []
                    self.subtitles.reset(storingIn:library)
                    self.subtitles.begin(target,library:library,scope:self.historyScope)
                    self.hasPlayed = false; self.lastSaved = 0
                    self.heartbeat = PlaybackHeartbeat()
                    self.progressVisit = UUID()
                    self.startedAt = Int(Date.now.timeIntervalSince1970)
                    self.duration = Double(streams.duration)
                    target.duration = streams.duration
                    self.source = target
                    self.postLoad = PlaybackPostLoad()
                    self.loadSponsorSegments(target)
                    self.loadPlayerExtensions(target)
                    self.recovery = SourceRecovery()
                    self.streams = streams
                    self.languages = streams.languages
                    let track = self.codecs.select(streams,wanted)
                    self.quality = track.id
                    self.install(track:track,streams:streams,jump:position,autoplay:resume)
                } else {
                    self.seek(position)
                    if resume { self.play() }
                }
            } catch {
                guard let self,self.iteration == token,!Task.isCancelled,self.source?.key == current.key,
                      self.storyPrompt?.id == question,self.historyScope == library.historyScope,
                      library.activeVideo === self else { return }
                self.promptPauseVersion = selectionVersion
                self.resumeAfterQuestion = restoreOnFailure
                self.choiceFailure = "互动分支切换失败，可重新选择。\(error.localizedDescription)"
            }
        }
    }

    private func resetSpecialFiles() {
        specialReader?.cancel()
        specialReader = nil
        specialFiles = nil
    }
    private var canReadSpecialFiles:Bool {
        UIApplication.shared.applicationState != .background && !inPictureInPicture &&
            !requestingPicture && library?.privacy.locked == false &&
            UserDefaults.standard.object(forKey:"dmAdvanced") as? Bool != false
    }
    private func refreshSpecialFiles(_ identity:BulletWindow.Source) {
        guard let snapshot = specialFiles else { return }
        guard snapshot.source == identity,bulletWindow.source == identity,!bulletWindow.stopped else {
            resetSpecialFiles()
            return
        }
        guard canReadSpecialFiles else {
            if specialReader != nil || snapshot.loaded != nil {
                resetSpecialFiles()
                specialFiles = snapshot.unloaded()
                if bulletWindow.supplement([],for:identity) { publishBullets() }
            }
            return
        }
        guard !bulletScrubbing else { return }
        let clock = bulletClock
        guard specialReader == nil,!SpecialDanmakuPolicy.fresh(snapshot.loaded,now:clock) else { return }
        // Independent of the normal segment request. A failed CDN index
        // cannot block or close the video CID's ordinary comments.
        specialRequestClock = clock
        specialReader = Task { [weak self] in
            let reader = Task.detached(priority:.utility) { try await snapshot.refreshed(clock) }
            let next = await withTaskCancellationHandler(operation:{
                try? await reader.value
            },onCancel:{ reader.cancel() })
            guard !Task.isCancelled,let self else { return }
            self.specialReader = nil
            guard self.specialFiles?.source == identity,self.activeBulletSource == identity,
                  self.bulletWindow.source == identity,!self.bulletWindow.stopped,self.canReadSpecialFiles else { return }
            guard let next else { self.resetSpecialFiles(); return }
            self.specialFiles = next
            // A cold index can finish after a seek. Reuse only the index
            // and durations, and wait for the new time range before drawing.
            guard SpecialDanmakuPolicy.fresh(next.loaded,now:self.bulletClock,limit:SpecialDanmakuPolicy.horizon)
            else { self.refreshSpecialFiles(identity); return }
            if self.bulletWindow.supplement(next.rows,for:identity) { self.publishBullets() }
        }
    }
    private func resetBullets(keeping hidden:BulletWindow.Source? = nil) {
        resetSpecialFiles()
        comments?.cancel()
        comments = nil
        poolGeneration = UUID()
        poolFocus = nil
        bulletWindow.reset(keeping:hidden)
        if hidden == nil || commandCards.source != hidden { commandCards = CommandDanmakuSession() }
        bulletWeightStatus = ""
        bulletDurationGate = BulletDurationGate()
        bullets = BulletSnapshot()
        selectedBullet = nil
        bulletHits.clear()
    }

    private var bulletSource:BulletWindow.Source? {
        guard displacedIntent == nil,let item = source,item.cid > 0,item.episodeHidesBullets != true,!live,!audioOnly,let library,
              historyScope == library.historyScope,owner == library.account?.id else { return nil }
        return .init(session:iteration,key:item.key,cid:item.cid,offline:offline || localCopy != nil,
                     aid:item.aid,scope:historyScope)
    }
    private var permittedBulletSource:BulletWindow.Source? {
        guard let identity = bulletSource,bulletRestriction?.source != identity else { return nil }
        return identity
    }
    var companionBulletSource:BulletWindow.Source? { permittedBulletSource }
    var companionBulletRestriction:Danmaku.Restriction? {
        guard let current = bulletSource,bulletRestriction?.source == current else { return nil }
        return bulletRestriction?.reason
    }
    private var bulletsDisabled:Bool { UserDefaults.standard.object(forKey:"danmaku") as? Bool == false }
    @ObservationIgnored private var maskMetadata:(target:OfficialMask.Target,source:OfficialMask.Source?)?
    @ObservationIgnored private var maskCache = OfficialMask.SessionCache()
    var maskStatus = ""
    func discardMaskReader() {
        maskCache.clear()
        maskStatus = ""
    }
    var maskTarget:OfficialMask.Target? {
        guard ready,!live,!audioOnly,!offline,!inPictureInPicture,!storySwitching,story == nil,
              let source,source.kind == .video,source.episode == 0,source.interactive != true,
              let identity = activeBulletSource,!identity.offline,let library,library.activeVideo === self,
              !library.privacy.locked else { return nil }
        return .init(session:iteration,key:source.key,cid:source.cid)
    }
    func maskFile(for target:OfficialMask.Target) async throws -> MaskReader? {
        try Task.checkCancellation()
        guard maskTarget == target else { throw CancellationError() }
        if let cached = maskCache.cached(for:target) { return cached }
        let generation = maskCache.generation
        // Usually playerInfo is in flight for subtitles. Reuse even a confirmed
        // absence of dm_mask. A failed lookup can be retried on the next toggle.
        for _ in 0..<15 {
            guard maskTarget == target else { throw CancellationError() }
            if maskMetadata?.target == target { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard maskTarget == target,let source else { throw CancellationError() }
        if maskMetadata?.target != target {
            let info = try await playerInfo(for:source)
            try Task.checkCancellation()
            guard maskTarget == target else { throw CancellationError() }
            maskMetadata = (target,OfficialMask.Source(info,target:target))
        }
        guard generation == maskCache.generation else { throw CancellationError() }
        guard let request = maskMetadata?.source,request.target == target else { return nil }
        let incoming:MaskReader
        do { incoming = try await Service.shared.maskFile(request) }
        catch {
            // Re-read metadata on explicit retry, including an expired URL.
            if !Task.isCancelled,generation == maskCache.generation,maskMetadata?.target == target {
                maskMetadata = nil
            }
            throw error
        }
        try Task.checkCancellation()
        guard maskTarget == target,maskCache.store(incoming,for:target,generation:generation) else {
            throw CancellationError()
        }
        return incoming
    }
    private var poolGeneration = UUID()
    @ObservationIgnored private weak var poolFocus:BulletSelection?
    var poolPage:FullscreenBulletPool.Page? {
        guard poolAvailable,let identity = activeBulletSource,let library,library.activeVideo === self,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              ready,inFullScreen,!inPictureInPicture,!requestingPicture,!controlsLocked,!library.privacy.locked,
              !library.showLogin,!usingProjection,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              error == nil,!storySwitching,storyPrompt == nil else { return nil }
        return .init(source:identity,generation:poolGeneration,revision:bullets.revision,segments:bulletWindow.segments)
    }
    func poolVotes(for page:FullscreenBulletPool.Page) -> [String:DanmakuVote] {
        guard page == poolPage,!page.source.offline else { return [:] }
        return bulletWindow.votes
    }
    func focusPoolRow(_ row:Bullet,page:FullscreenBulletPool.Page,native:FullscreenMenu.Visit? = nil) -> BulletSelection? {
        let focus = BulletSelection(id:UUID(),row:row,pool:page,native:native)
        return claimPoolFocus(focus) ? focus : nil
    }
    // A direct AVKit tap and a tap in the list share the same selection
    // checks. Only the presented sheet holds the selection strongly.
    func claimPoolFocus(_ focus:BulletSelection) -> Bool {
        guard focus.native == nil || focus.native == nativeToolVisit,
              let page = focus.pool,page == poolPage,selectedBullet == nil,poolFocus == nil,
              page.contains(focus.row,in:bullets),!bulletWindow.recalled.contains(focus.row.id) else { return false }
        poolFocus = focus
        return true
    }
    func recognizesBullet(_ selection:BulletSelection) -> Bool {
        if let page = selection.pool {
            if let native = selection.native,native != nativeToolVisit { return false }
            return poolFocus === selection && selectedBullet == nil && page == poolPage &&
                !bulletWindow.recalled.contains(selection.row.id)
        }
        return selectedBullet === selection
    }
    func clearPoolFocus(_ selection:BulletSelection) {
        if poolFocus === selection { poolFocus = nil }
    }
    var poolAvailable:Bool {
        // The window is not observed directly, but replacing the published
        // snapshot must reconsider the menu even when the playhead is paused.
        _ = bullets.revision
        guard let identity = activeBulletSource,identity == bulletWindow.source else { return false }
        return !bulletWindow.stopped
    }
    private var activeBulletSource:BulletWindow.Source? {
        bulletsDisabled ? nil : permittedBulletSource
    }
    // The toggle can race a metadata or segment completion between monitor ticks.
    private func resetInactiveBullets() {
        let hidden = bulletsDisabled ? permittedBulletSource : nil
        let stale = bulletWindow.retainedSource != nil && bulletWindow.retainedSource != hidden
        if bulletWindow.source != nil || bulletDurationGate.waiting || stale {
            resetBullets(keeping:hidden)
        }
    }
    var bulletSendingRestriction:String? {
        if let target = postDisabledFor,target == bulletSource { return Danmaku.Restriction.postingDisabled.message }
        guard let identity = bulletSource,let bulletRestriction,bulletRestriction.source == identity else { return nil }
        return bulletRestriction.reason.message
    }

    func postingTarget(for item:Media,user:Int) -> BulletWindow.Source? {
        guard let identity = bulletSource,!identity.offline,user == owner,identity.key == item.key,
              bulletRestriction?.source != identity,postDisabledFor != identity,
              source?.bv == item.bv,item.cid == identity.cid,!storySwitching else { return nil }
        return identity
    }

    var bulletToolbarSource:BulletWindow.Source? {
        guard let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              let identity = activeBulletSource,identity == bulletWindow.source,!bulletWindow.stopped,
              !interruption.active,!bulletScrubbing,!requestingPicture,!usingProjection,
              !player.isExternalPlaybackActive else { return nil }
        return identity
    }
    func danmakuTarget(_ selection:BulletSelection) -> DanmakuActionTarget? {
        guard recognizesBullet(selection),let library,library.activeVideo === self,!library.privacy.locked,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              let identity = activeBulletSource,identity == bulletWindow.source,!bulletWindow.stopped,
              !bulletWindow.recalled.contains(selection.row.id),ready,error == nil,!storySwitching,
              !inPictureInPicture,!requestingPicture,!usingProjection,!controlsLocked,!library.showLogin,
              !dlna.active,!dlna.busy,!player.isExternalPlaybackActive,!interruption.active,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return nil }
        return DanmakuActionTarget(row:selection.row,source:identity,scope:historyScope)
    }
    private(set) var hotVoteRevision:UInt = 0
    var danmakuExportSource:BulletWindow.Source? {
        guard let identity = activeBulletSource,let library,library.activeVideo === self,
              !library.privacy.locked,!storySwitching,!bulletWindow.stopped,
              identity == bulletWindow.source,identity.scope == library.historyScope else { return nil }
        return identity
    }
    func danmakuExportSnapshot() -> DanmakuPackPolicy.Snapshot? {
        guard let identity = danmakuExportSource,let item = source,item.cid == identity.cid else { return nil }
        let allowed = !identity.offline && !UserDefaults.standard.bool(forKey:"privateMode") &&
            extensionTrackRevision == BpxLocalTrackStore.revision
        let extra = allowed ? (extensionResult?.bullets ?? []) : []
        return .init(source:identity,title:item.title,bv:item.bv,rows:bulletWindow.rows,extensions:extra)
    }
    var hotDanmakuVotes:[String:DanmakuVote] {
        guard let identity = activeBulletSource,identity == bulletWindow.source,!identity.offline else { return [:] }
        return bulletWindow.votes
    }
    func danmakuStatus(_ target:DanmakuActionTarget) -> (vote:DanmakuVote?,reported:Bool) {
        guard target.source == bulletWindow.source,target.scope == historyScope else { return (nil,false) }
        return (bulletWindow.votes[target.dmid],bulletWindow.reported.contains(target.dmid))
    }
    func applyDanmaku(_ result:DanmakuAction.Result,to selection:BulletSelection,target:DanmakuActionTarget) -> Bool {
        guard danmakuTarget(selection) == target,
              bulletWindow.remember(result,for:target,fallbackCount:selection.row.targetLikes) else { return false }
        hotVoteRevision &+= 1
        if selection.pool != nil,case .recalled = result { clearPoolFocus(selection) }
        if case .recalled(let feedback) = result {
            selectedBullet = nil
            bulletHits.clear()
            publishBullets(echo:true)
            showFeedback(.message(feedback,"checkmark.circle"),seconds:2.5)
        }
        return true
    }

    func echoBullet(_ row:Bullet,target:BulletWindow.Source) {
        guard target == activeBulletSource,!target.offline,let scope = target.scope,
              row.localMID == scope.primary,row.mine(scope.primary),let library,
              library.activeVideo === self,!library.privacy.locked,!library.showLogin,!storySwitching else { return }
        updateBulletWindow(target)
        // Match DanmakuManager.addLocalDanmaku's immediate offset timestamp.
        // A seek in progress keeps the original sent position for replay.
        let displayTime = pendingSeek == nil && !bulletScrubbing ? bulletClock.standard : nil
        if bulletWindow.add(row,for:target,displayTime:displayTime) { publishBullets(echo:true) }
    }

    private var bulletDuration:Double {
        BulletDurationGate.hint(player:duration,metadata:Double(source?.duration ?? 0))
    }

    // AVKit's own scrubber bypasses movePlayhead. Its notification may
    // also be delivered after a newer item or an explicit seek took over.
    func alignBulletWindow(afterJumpOf item:AVPlayerItem) {
        guard item === player.currentItem,pendingSeek == nil,!bulletScrubbing,
              ready,error == nil,!storySwitching,!live,!audioOnly,!usingProjection,
              !dlna.active,!inPictureInPicture,let library,library.activeVideo === self,
              !library.privacy.locked,activeBulletSource != nil else { return }
        fetchBullets(discontinuity:true)
    }

    private func updateBulletWindow(_ identity:BulletWindow.Source,replay:Bool = false,discontinuity:Bool = false) {
        // Retain the existing window, restrictions and retry clock. Already
        // issued reads can finish, but never advance the old timeline here.
        guard !bulletScrubbing else { return }
        let previous = bulletWindow.pending
        let metadata = bulletWindow.metadata
        if let old = commandCards.source,old != identity { commandCards = CommandDanmakuSession() }
        var cachedCount:Int?
        if identity.offline,let copy = localCopy,copy.id == identity.key,copy.item.cid == identity.cid {
            if copy.resources?.requested.danmaku == true { cachedCount = copy.resources?.expected }
            if bulletWindow.source != identity {
                resetSpecialFiles()
                specialFiles = SpecialDanmakuSource(source:identity,copy:copy)
            }
        }
        let clock = bulletClock
        let changed = bulletWindow.move(to:identity,time:clock.standard,duration:bulletDuration,
                                        requireWeights:wantsCloudWeights,cachedSegments:cachedCount,
                                        seekRevision:seekRevision,offset:clock.offset,
                                        discontinuity:discontinuity || replay)
        if previous != bulletWindow.pending || metadata != bulletWindow.metadata { comments?.cancel(); comments = nil }
        var sceneChanged = false
        if discontinuity || replay,let snapshot = specialFiles,snapshot.source == identity,canReadSpecialFiles {
            let action = SpecialDanmakuPolicy.Seek(loaded:snapshot.loaded,reading:specialRequestClock,
                                                  target:clock,replay:replay)
            if action.cancelReader {
                specialReader?.cancel()
                specialReader = nil
            }
            sceneChanged = bulletWindow.supplement(action.reuseRows ? snapshot.rows : [],for:identity)
        }
        refreshSpecialFiles(identity)
        if changed || replay || sceneChanged {
            poolGeneration = UUID()
            poolFocus = nil
            selectedBullet = nil
            publishBullets(replay:replay)
        }
    }
    private func publishBullets(echo:Bool = false,replay:Bool = false) {
        updateWeightStatus()
        let extra = activeBulletSource != nil && activeBulletSource == bulletWindow.source
            ? extensionResult?.bullets ?? [] : []
        guard let next = bulletWindow.snapshot(replacing:bullets,echo:echo,extensions:extra,replay:replay) else { return }
        bulletHits.clear()
        if next.isEmpty { selectedBullet = nil }
        bullets = next
    }

    // Request the current CID's count once, without awaiting it in the
    // AVPlayer monitor. A failed optional hint may fall back to the duration.
    private func readBulletMetadata(_ request:BulletWindow.Metadata) {
        comments = Task { [weak self] in
            let identity = request.source
            var metadata:Danmaku.Metadata?
            var reason:Danmaku.Restriction?
            var stop = false
            do {
                guard let scope = identity.scope else { throw CancellationError() }
                metadata = try await Service.shared.danmakuMetadata(cid:identity.cid,aid:identity.aid,scope:scope)
            } catch {
                reason = Danmaku.restriction(error)
                stop = reason != nil
            }
            guard let self,!Task.isCancelled,self.bulletWindow.metadata == request else { return }
            self.comments = nil
            guard self.activeBulletSource == identity else { self.resetInactiveBullets(); return }
            if let reason { self.bulletRestriction = (identity,reason) }
            self.bulletWindow.finishMetadata(request,count:metadata?.count,stop:stop)
            if let metadata,!stop {
                self.commandCards.install(metadata.cards,for:identity)
                if !metadata.special.isEmpty,!identity.offline {
                    self.resetSpecialFiles()
                    self.specialFiles = SpecialDanmakuSource(source:identity,urls:metadata.special)
                }
            }
            if stop { self.publishBullets(); return }
            self.fetchBullets()
        }
    }

    // A detached or floating host must never borrow the new display's output.
    var ambientDisplay:AVPlayerViewController? {
        guard seat.ownsDetail || portraitPager,let display,display.player === player,
              let library,library.activeVideo === self,!library.privacy.locked,
              historyScope == library.historyScope,owner == library.account?.id else { return nil }
        return display
    }
    private var bulletPlacement:DanmakuRenderPolicy.Placement?
    private func updateBulletPlacement(_ host:AVPlayerViewController) {
        guard !bullets.isEmpty || !commandCards.items.isEmpty,host === display,host.player === player,let overlay = host.contentOverlayView,
              let view = host.viewIfLoaded,view.window != nil,overlay.window === view.window else { return }
        let rect = overlay.convert(host.videoBounds,from:view)
        guard let next = DanmakuRenderPolicy.Placement(rect,overlay:overlay.bounds.size),
              bulletPlacement != next else { return }
        // This is observed by the Canvas even when the link is paused. The
        // existing playback monitor also catches AVKit's delayed layout pass.
        bulletPlacement = next
    }
    var portraitBulletFrame:PortraitDanmakuFrame? {
        guard portraitPager,!inPictureInPicture,let display,let overlay = display.contentOverlayView,
              let viewport = display.parent as? PlayerViewport,let host = viewport.viewIfLoaded,
              let window = host.window,overlay.window === window else { return nil }
        // Track these changes while paused too. convert applies pan and zoom
        // once, including the player's own fit/crop transform.
        _ = (zoomScale,zoomPanX,zoomPanY,frameMode)
        let rect = host.convert(bulletBounds,from:overlay)
        let inset = host.convert(CGPoint(x:0,y:window.safeAreaInsets.top),from:window).y
        return PortraitDanmakuFrame(video:rect,landscape:(videoPresentationAspect ?? 0) > 1,
                                     safeTop:max(host.safeAreaInsets.top,inset))
    }
    var bulletBounds:CGRect {
        guard let display,let overlay = display.contentOverlayView else { return .zero }
        // Read the observed placement while paused. Use live bounds on the
        // first frame of a resize and while animating or actively playing.
        if let placement = bulletPlacement,placement.overlay == overlay.bounds.size,
           player.timeControlStatus == .paused { return placement.rect }
        return overlay.convert(display.videoBounds,from:display.view)
    }

    #if DEBUG && targetEnvironment(simulator)
    private let surfaceProbeEnabled = ProcessInfo.processInfo.arguments.contains("--surface-check")
    private let inlineProbe = ProcessInfo.processInfo.arguments.contains("--inline-clock-check")
    @ObservationIgnored private var foldPosition:Double?
    @ObservationIgnored private var unfoldPosition:Double?
    @ObservationIgnored private var manualPosition:Double?
    @ObservationIgnored private var inlineEnded = false
    @ObservationIgnored private var inlineVisit = "manual"

    // Keep this independent of button labels. A tap after EOF would restart
    // the fixture and a later natural stop must never count as a manual pause.
    private func inlinePauseSample() -> String {
        guard !inlineEnded,rate == 0.5,playCommands == 2,!playing,!requestedPlay,
              player.timeControlStatus == .paused,sound.timeControlStatus == .paused,
              player.currentItem?.status == .readyToPlay,sound.currentItem?.status == .readyToPlay,
              let foldPosition,let unfoldPosition,let manualPosition,
              settledPreviewSeek(at:manualPosition) else { return "" }
        let samples = [foldPosition,unfoldPosition,manualPosition,player.currentTime().seconds,sound.currentTime().seconds]
        guard samples.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 29.8 }) else { return "" }
        let times = samples.map { String(Int(($0 * 1000).rounded())) }.joined(separator:"/")
        return "inline-ms \(inlineVisit) \(ProcessInfo.processInfo.processIdentifier) \(times)"
    }
    private(set) var surfaceSeekState = ""
    private func updateSurfaceProbe(rendered:Bool) {
        var next = ""
        if rendered,inFullScreen,let frame = bulletPlacement,frame.overlay.width > frame.overlay.height,
           frame.rect.width > frame.overlay.width * 0.7,frame.rect.height > frame.overlay.height * 0.7,
           let display,let overlay = display.contentOverlayView,frame.overlay == overlay.bounds.size,
           frame.rect == overlay.convert(display.videoBounds,from:display.view),
           firstFrame,sound.currentItem?.status == .readyToPlay {
            if settledPreviewSeek(at:3) { next = "settled-3" }
            else if settledPreviewSeek(at:8) { next = "settled-8" }
        }
        if inlineProbe,rendered,!inFullScreen { next = inlinePauseSample() }
        if surfaceSeekState != next { surfaceSeekState = next }
    }
    #endif

    var bulletMediaTime:Double {
        let current = player.currentTime().seconds
        return pendingSeek == nil && current.isFinite && current >= 0 ? current : clock
    }
    var bulletClock:DanmakuPlaybackTime {
        DanmakuPlaybackTime(media:bulletMediaTime,offset:UserDefaults.standard.double(forKey:"dmOffset"))
    }
    var bulletTime:Double { bulletClock.standard }

    private func fetchBullets(discontinuity:Bool = false,replay:Bool = false) {
        guard let identity = activeBulletSource else { resetInactiveBullets(); return }
        guard !bulletScrubbing else { return }
        #if DEBUG && targetEnvironment(simulator)
        if BranchPreview.enabled || testingMedia { return }
        #endif
        let now = ProcessInfo.processInfo.systemUptime
        // The monitor polls a little faster while AVPlayer is learning a duration.
        // Existing segments, local files and local echoes never need this delay.
        if bulletDurationGate.deferFirstWindow(cid:identity.cid,enabled:true,
              cached:identity.offline || bulletWindow.source == identity,hint:bulletDuration,now:now) { return }
        updateBulletWindow(identity,replay:replay,discontinuity:discontinuity)
        if let metadata = bulletWindow.beginMetadata() { readBulletMetadata(metadata); return }
        guard let request = bulletWindow.next(now:now) else { return }
        let copy = localCopy
        comments = Task { [weak self] in
            let result:Danmaku.BatchResult?
            var reason:Danmaku.Restriction?
            var stop = false
            do {
                try Task.checkCancellation()
                if identity.offline {
                    guard let copy,copy.item.cid == identity.cid else { throw Failure("没有本地弹幕") }
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.arguments.contains("--surface-check"),copy.id == SampleTransfer.sample.key {
                        // Only the UI fixture receives these synthetic comments. The actual
                        // saved movie, clock, parser, filter, window and canvas are used.
                        let xml = """
                        <i><d p="0,1,25,16777215,0,0,a,501">前方高能</d>
                        <d p="0.2,1,25,16777215,0,0,b,502">前方高能</d>
                        <d p="1,7,36,65535,0,0,c,503">[0.1,0.32,"1-0.7",18,"轨迹测试",0,0,0.68,0.32,12,500,"false","","0"]</d></i>
                        """
                        result = .init(rows:try Danmaku.parseXML(Data(xml.utf8)),whole:true,weighted:false)
                    } else {
                        result = try await CacheTransfer.bulletBatch(copy,segment:request.segment)
                    }
                    #else
                    result = try await CacheTransfer.bulletBatch(copy,segment:request.segment)
                    #endif
                } else {
                    result = try await Danmaku.load(request)
                }
            } catch {
                result = nil
                if !identity.offline {
                    reason = Danmaku.restriction(error)
                    stop = reason != nil
                }
            }
            guard let self,!Task.isCancelled,self.bulletWindow.pending == request else { return }
            self.comments = nil
            guard self.activeBulletSource == identity else { self.resetInactiveBullets(); return }
            // Validate the live source, weight and full window before
            // recording even a denial. A stale read cannot close its successor.
            self.updateBulletWindow(identity)
            if self.bulletWindow.pending == request {
                if !identity.offline,request.requireWeights != self.wantsCloudWeights {
                    // A drag suspends updateBulletWindow. Relinquish the
                    // finished task even if the user toggles back before release.
                    self.bulletWindow.discard(request)
                    self.fetchBullets()
                    return
                }
                if let reason { self.bulletRestriction = (identity,reason) }
                self.bulletWindow.accept(request,rows:result?.rows,now:ProcessInfo.processInfo.systemUptime,
                                         wholeVideo:result?.whole ?? false,stop:stop,weighted:result?.weighted ?? false,
                                         styles:result?.styles ?? [:])
                self.publishBullets()
            }
            self.fetchBullets()
        }
    }
    var chapterListOrigin:NativeChapterList.Origin? {
        guard let library,let scope = historyScope,let source,ownsMute(library),library.ready,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked,!library.showLogin,!controlsLocked,!audioOnly,!live,
              !storySwitching,storyPrompt == nil,!inPictureInPicture,!requestingPicture,
              !interruption.active,surfaceSeekable,dlna.active || (ready && !busy && error == nil)
        else { return nil }
        return .init(visit:iteration,session:scope.session,pair:failurePair,output:outputRevision,
                     page:seat.detail,receiver:dlna.sessionID,media:source.key,full:inFullScreen)
    }
    @discardableResult func selectChapter(_ row:NativeChapterList.Row,list:NativeChapterList,
                                         from origin:NativeChapterList.Origin?) -> Bool {
        guard let origin,origin == chapterListOrigin,UIApplication.shared.applicationState == .active,
              list.mayJump(row,in:chapters,duration:surfaceDuration) else { return false }
        if list.current(surfaceClock)?.id != row.id,
           UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false {
            UIImpactFeedbackGenerator(style:.light).impactOccurred()
        }
        surfaceSeek(row.chapter.seek,session:origin.receiver)
        return true
    }
    func jumpChapter(_ chapter:Chapter) {
        guard ready,!live,!audioOnly,!storySwitching,storyPrompt == nil,chapters.contains(chapter),
              chapter.seek.isFinite,chapter.seek >= 0,chapter.seek < surfaceDuration else { return }
        surfaceSeek(chapter.seek,session:dlna.sessionID)
    }
    @ObservationIgnored private var extensionJob:Task<Void,Never>?
    @ObservationIgnored private var extensionRequest = UUID()
    @ObservationIgnored private var officialChapters:[Chapter] = []
    @ObservationIgnored private var controlEvents = BpxControl.Events()
    @ObservationIgnored private var controlCooldown = BpxControl.Cooldown()
    @ObservationIgnored private var controlJob:Task<Void,Never>?
    @ObservationIgnored private var controlRequest = UUID()
    private func clearControlEvents() {
        controlJob?.cancel()
        controlJob = nil
        controlRequest = UUID()
        controlEvents = BpxControl.Events()
        controlCooldown = BpxControl.Cooldown()
    }
    private var canDispatchControls:Bool {
        guard let library,let item = source,item.kind == .video,item.episode == 0,item.cid > 0,
              item.interactive != true,!item.bv.isEmpty,ready,!busy,!offline,!live,!portraitPager,
              !audioOnly,library.activeVideo === self,historyScope == library.historyScope,
              owner == library.account?.id,!library.privacy.locked,!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode"),UIApplication.shared.applicationState == .active,
              !usingProjection,!player.isExternalPlaybackActive,!inPictureInPicture,!requestingPicture,
              !dlna.active,!dlna.busy,!interruption.active,displacedIntent == nil,error == nil,
              previewOwner == nil,dragPreview == nil,pendingSeek == nil,!heldRate.pressing,!heldRate.locked,
              !abLoop.isActive,story == nil,!storySwitching,seat.floating == nil,
              clock.isFinite,clock >= 0,duration.isFinite,duration > 0,duration < Double(Int32.max)
        else { return false }
        return true
    }
    @ObservationIgnored private var controllerRevision:String?
    @ObservationIgnored private var localControllers = [BpxLocalTrack]()
    private func sampleControls(finished:Bool = false) {
        let prefs = UserDefaults.standard
        if prefs.bool(forKey:"privateMode") {
            if controllerRevision != nil || controlJob != nil {
                controllerRevision = nil
                localControllers = []
                clearControlEvents()
            }
            return
        }
        let revision = BpxLocalTrackStore.revision
        if controllerRevision != revision {
            clearControlEvents()
            localControllers = BpxLocalTrackStore.controllers
            controllerRevision = revision
        }
        let study = BpxControl.Study(prefs)
        guard study != nil || !localControllers.isEmpty,canDispatchControls,let item = source else { return }
        let running = !finished && player.timeControlStatus == .playing && player.rate > 0
        if !finished && player.timeControlStatus == .waitingToPlayAtSpecifiedRate { return }
        let now = ProcessInfo.processInfo.systemUptime
        let events = controlEvents.sample(playing:running,finished:finished,rate:rate,now:now)
        guard !events.isEmpty else { return }
        let handlers = localControllers.filter { script in
            events.contains { script.subscription?.accepts($0) == true }
        }
        let builtin = events.first { study?.handles($0,position:clock,rate:rate) == true }
        guard builtin != nil || !handlers.isEmpty else { return }
        let token = iteration,seek = seekRevision,observed = rate,request = UUID(),route = outputRevision
        let milliseconds = Int(min(duration,clock)*1000),length = Int(duration)
        let actionScope = historyScope
        controlJob?.cancel()
        controlRequest = request
        controlJob = Task { @MainActor [weak self] in
            defer { if self?.controlRequest == request { self?.controlJob = nil } }
            func current() -> Bool {
                guard let self,!Task.isCancelled,self.controlRequest == request,self.iteration == token,
                      self.seekRevision == seek,self.outputRevision == route,self.rate == observed,
                      self.source?.key == item.key,self.historyScope == actionScope,self.canDispatchControls,
                      BpxLocalTrackStore.revision == revision,
                      ProcessInfo.processInfo.systemUptime-now < 4 else { return false }
                if finished { return self.player.rate == 0 && self.clock >= self.duration-0.2 }
                return running ? self.player.timeControlStatus == .playing : self.player.timeControlStatus == .paused
            }
            for event in events {
                guard current() else { return }
                let input:[String:Any] = ["event":event.rawValue,"bvid":item.bv,"aid":item.aid,"cid":item.cid,
                    "durationSec":length,"positionMs":milliseconds,"rate":observed,"isPlaying":running]
                if event == builtin,let study,study == BpxControl.Study(prefs),
                   let result = try? await ScriptRuntime.cookbook("smart-player-control",handler:"onPlayerEvent",
                                                                input:input,settings:study.options),
                   current(),let self,study == BpxControl.Study(prefs),
                   study.handles(event,position:self.clock,rate:self.rate),
                   let action = BpxControl.Action(result,canControl:true,duration:self.duration) {
                    self.applyControl(action,id:BpxControl.Study.id,name:"学习模式")
                }
                for script in handlers {
                    guard current() else { return }
                    guard let grants = script.subscription,grants.accepts(event) else { continue }
                    let remaining = 4 - (ProcessInfo.processInfo.systemUptime-now)
                    guard let result = try? await ScriptRuntime.offlinePlayerTrack(script,mount:.control,input:input,budget:min(2,remaining),
                        owner:{ current() ? actionScope : nil }),
                          current(),let self,let action = BpxControl.Action(result,canControl:grants.canControl,duration:self.duration)
                    else { continue }
                    // Completion is owned by the player. An asynchronous reply
                    // cannot rewind an ended item or cancel automatic advance.
                    if finished && action.operation != .toast { continue }
                    self.applyControl(action,id:"local." + script.id,name:script.title)
                }
            }
        }
    }
    private func applyControl(_ action:BpxControl.Action,id:String,name:String) {
        guard canDispatchControls,controlCooldown.allow(action.operation,by:id,now:ProcessInfo.processInfo.systemUptime) else { return }
        let fallback:String
        switch action.operation {
        case .seek(let target):
            seek(target)
            fallback = "已跳转到 " + Format.clock(Int(target))
        case .setRate(let value):
            applyRate(value)
            fallback = "已切换至 \(value)×"
        case .pause:
            pause()
            fallback = "已暂停"
        case .toast:
            fallback = ""
        }
        notice = String(name.prefix(32)) + " · " + action.message.or(fallback)
    }
    @ObservationIgnored private var extensionResult:BpxPlayerTrackPolicy?
    @ObservationIgnored private var extensionTrackRevision:String?
    @ObservationIgnored private var captionFallback = false

    private func clearPlayerExtensions() {
        clearControlEvents()
        extensionJob?.cancel()
        extensionJob = nil
        extensionRequest = UUID()
        extensionResult = nil
        extensionTrackRevision = nil
        officialChapters = []
        captionFallback = false
    }
    // Metadata is already resolved by videoDetail and playbackSelection.
    // Neither an optional script nor a missing player-info response gates playback.
    private func loadPlayerExtensions(_ item:Media) {
        clearPlayerExtensions()
        let prefs = UserDefaults.standard
        guard !audioOnly,!offline,item.kind == .video,item.episode == 0,item.cid > 0,
              item.bv.hasPrefix("BV"),let library,!library.privacy.locked,
              !prefs.bool(forKey:"privateMode"),let scope = historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
        let desc = prefs.bool(forKey:"bpxDescChapters") && !item.details.trimmed.isEmpty
        guard desc || BpxLocalTrackStore.hasEnabled else { return }
        let revision = BpxLocalTrackStore.revision
        let token = iteration,session = subtitles.identity,request = extensionRequest
        let length = duration.isFinite && duration > 0 && duration < Double(Int32.max) ? Int(duration) : max(0,item.duration)
        let plan = postLoad
        extensionJob = Task { @MainActor [weak self,weak library] in
            do { try await plan.wait(.extensions) } catch { return }
            func current() -> Bool {
                guard let self,let library,!Task.isCancelled,self.iteration == token,
                      self.extensionRequest == request,self.subtitles.identity == session,
                      self.source?.key == item.key,self.source?.cid == item.cid,self.source?.bv == item.bv,
                      self.historyScope == scope,self.owner == library.account?.id,
                      scope.accepts(library.historyScope,loggedIn:library.account?.id),
                      !library.privacy.locked,!prefs.bool(forKey:"privateMode"),
                      BpxLocalTrackStore.revision == revision else { return false }
                return true
            }
            guard current() else { return }
            let timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.seconds(18)) } catch { return }
                if self?.extensionRequest == request { self?.extensionJob?.cancel() }
            }
            defer {
                timer.cancel()
                if self?.extensionRequest == request { self?.extensionJob = nil }
            }
            let input:[String:Any] = ["bvid":item.bv,"aid":item.aid,"cid":item.cid,"title":item.title,
                "desc":item.details,"url":"https://www.bilibili.com/video/" + item.bv,"durationSec":length]
            var results:[Wire] = []
            if desc {
                let settings:[String:Any] = [
                    "minGapSec":min(60,max(5,prefs.object(forKey:"bpxDescGap") as? Int ?? 10)),
                    "minChapters":min(5,max(1,prefs.object(forKey:"bpxDescCount") as? Int ?? 2)),
                    "maxLabelLen":min(40,max(10,prefs.object(forKey:"bpxDescLabel") as? Int ?? 22))]
                if let response = try? await ScriptRuntime.cookbook("desc-chapters",handler:"loadTracks",
                                                                     input:input,settings:settings),
                   current(),prefs.bool(forKey:"bpxDescChapters") {
                    results.append(response)
                    self?.acceptPlayerExtensions(results)
                }
            }
            guard current(),BpxLocalTrackStore.hasEnabled else { return }
            let local = await BpxLocalTrackStore.run(input:input,owner:{ current() ? scope : nil })
            guard current(),!local.isEmpty else { return }
            if !prefs.bool(forKey:"bpxDescChapters") { results.removeAll() }
            self?.acceptPlayerExtensions(results + local)
        }
    }
    private func acceptPlayerExtensions(_ rows:[Wire]) {
        let policy = BpxPlayerTrackPolicy(rows)
        guard !policy.isEmpty else { return }
        extensionResult = policy
        extensionTrackRevision = BpxLocalTrackStore.revision
        chapters = policy.chapters(official:officialChapters,duration:duration)
        refreshHighlights()
        if subtitles.initialized || captionFallback {
            subtitles.installExtension(policy,muted:mutedByUser || volume == 0)
        }
        if !policy.bullets.isEmpty,let identity = activeBulletSource,identity == bulletWindow.source {
            publishBullets(echo:true)
        }
    }
    // OfflineVideoPlayerScreen / DownloadManager.refreshTaskSubtitle. Only
    // the explicit button in CaptionPanel may enter this network path.
    func refreshCachedCaptions(for media:Media,session:UUID) async throws -> Int {
        guard offline,!audioOnly,!live,subtitles.initialized,!subtitles.loadingDirectory,
              let library,let scope = historyScope,let cached = localCopy,
              OfflineCaptionPolicy.eligible(media),media.key == cached.id,media.bv == cached.item.bv,
              let disk = CacheTransfer.CaptionOwner(cached) else {
            throw Failure("缓存不完整或缺少视频标识，无法更新字幕")
        }
        let visit = iteration,voice = subtitles.voiceRevision
        let wifi = UserDefaults.standard.bool(forKey:"cacheWifi")
        let hidden = UserDefaults.standard.bool(forKey:"privateMode")
        let ticket = subtitles.startDirectoryLoad()
        defer { subtitles.endDirectoryLoad(ticket) }
        @MainActor func currentIndex() throws -> Int {
            guard !Task.isCancelled,iteration == visit,session == subtitles.identity,
                  subtitles.voiceRevision == voice,subtitles.ownsDirectory(ticket),
                  source?.key == media.key,source?.bv == media.bv,source?.cid == media.cid,
                  offline,!audioOnly,!live,!storySwitching,historyScope == scope,
                  owner == library.account?.id,scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  !library.privacy.locked,!library.showLogin,library.activeVideo === self,
                  hidden == UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            guard wifi == UserDefaults.standard.bool(forKey:"cacheWifi") else {
                throw Failure("下载网络设置已更改，请重新更新字幕")
            }
            guard let active = localCopy,OfflineCaptionPolicy.matches(cached,active),
                  let i = library.stored.firstIndex(where:{ $0.id == cached.id }),
                  OfflineCaptionPolicy.matches(cached,library.stored[i]),
                  CacheTransfer.CaptionOwner(library.stored[i]) == disk else {
                throw Failure("视频缓存已删除或替换，未更新字幕")
            }
            return i
        }
        _ = try currentIndex()
        let info:Wire
        do {
            info = try await Service.shared.offlineCaptionInfo(bv:media.bv,cid:media.cid,scope:scope,wifi:wifi)
        } catch {
            _ = try currentIndex()
            if error is CancellationError { throw CancellationError() }
            throw Failure(wifi ? "无法获取字幕列表，请检查 Wi-Fi 连接和账号权限" : "无法获取字幕列表，请检查网络和账号权限")
        }
        _ = try currentIndex()
        guard CaptionLoadPolicy.belongs(info,bv:media.bv,cid:media.cid) else {
            throw Failure("字幕列表与当前缓存分 P 不符，已保留本地字幕")
        }
        let tracks = CaptionTrack.read(info["subtitle"]["subtitles"].list)
        guard !tracks.isEmpty else { throw Failure("平台暂无可用字幕，已保留本地字幕") }
        let batch:CacheTransfer.CaptionBatch
        do {
            batch = try await CacheTransfer.stageCaptions(tracks,for:cached,owner:disk,wifi:wifi) { index in
                _ = try currentIndex()
                self.subtitles.reportOfflineProgress(ticket,index:index,count:tracks.count)
            }
        } catch {
            _ = try currentIndex()
            if error is CancellationError { throw CancellationError() }
            throw Failure("部分字幕未能下载或保存，请检查网络和可用空间。已保留本地字幕。")
        }
        var installed = false
        defer { if !installed { batch.discard() } }
        let index = try currentIndex()
        guard let choice = subtitles.refreshedOfflineSelection(batch.tracks,muted:mutedByUser || volume == 0) else {
            throw Failure("所选字幕已更改，请重新更新")
        }
        let saved:SavedVideo
        do {
            saved = try CacheTransfer.installCaptions(batch,for:cached,current:library.stored[index],
                owner:disk,expected:tracks.count) { updated in
                    var next = library.stored
                    next[index] = updated
                    try LibraryFiles.write(next,name:"offline.json")
                    library.stored = next
                }
        } catch {
            try Task.checkCancellation()
            throw Failure("无法更新字幕缓存记录，已保留本地字幕")
        }
        installed = true
        localCopy = saved
        subtitles.replaceOffline(saved,selection:choice)
        return batch.tracks.count
    }

    // A manual list refresh must not repeat interaction graph setup, alter
    // the current chapter list or consume a prepared cloud history response.
    func refreshCaptionDirectory(for media:Media,session:UUID) async throws {
        guard !offline,!audioOnly,!live,let library,let scope = historyScope,
              !media.bv.isEmpty,media.cid > 0,subtitles.initialized,!subtitles.lacksDirectory,
              !subtitles.loadingDirectory else { return }
        let visit = iteration,voice = subtitles.voiceRevision
        func current() -> Bool {
            !Task.isCancelled && iteration == visit && session == subtitles.identity &&
                voice == subtitles.voiceRevision && media.key == source?.key && media.bv == source?.bv &&
                media.cid == source?.cid && !library.privacy.locked && !library.showLogin &&
                !storySwitching && !offline && historyScope == scope &&
                scope.accepts(library.historyScope,loggedIn:library.account?.id)
        }
        guard current() else { return }
        let token = subtitles.startDirectoryLoad()
        defer { subtitles.endDirectoryLoad(token) }
        let info:Wire
        do {
            info = try await Service.shared.scopedRequest(.getPlayerInfo,
                ["bvid":media.bv,"cid":String(media.cid)],scope:scope,signed:true)
        } catch {
            guard current(),subtitles.ownsDirectory(token) else { return }
            throw Failure("字幕列表刷新失败，已保留当前字幕。请稍后重试。")
        }
        guard current(),subtitles.ownsDirectory(token) else { return }
        guard CaptionLoadPolicy.belongs(info,bv:media.bv,cid:media.cid) else {
            throw Failure("字幕列表与当前分 P 不符，已保留原列表。")
        }
        let data = info["subtitle"]
        subtitles.refreshDirectory(CaptionTrack.read(data["subtitles"].list),preferred:data["lan"].text,
                                   muted:mutedByUser || volume == 0)
        resolveOnlineSponsor()
    }
    func missingPlayerDetails(for key:String) {
        guard source?.key == key,!offline,!audioOnly,!subtitles.initialized,
              let library,historyScope == library.historyScope,owner == library.account?.id,
              !library.privacy.locked else { return }
        captionFallback = true
        if let extensionResult {
            subtitles.installExtension(extensionResult,muted:mutedByUser || volume == 0)
        }
    }
    func setPlayerDetails(_ info:Wire, for key:String) {
        guard source?.key == key, !offline, !audioOnly,historyScope == library?.historyScope else { return }
        if let source,let file = OfficialVibration.Source.supplemental(info,bv:source.bv,cid:source.cid) {
            vibrationFallback = file
        }
        if let source,source.episode == 0 {
            let target = OfficialMask.Target(session:iteration,key:key,cid:source.cid)
            maskMetadata = (target,OfficialMask.Source(info,target:target))
        }
        readLastPart(info,history:false)
        officialChapters = Chapter.normalized(info["view_points"].list,duration:duration)
        chapters = extensionResult?.chapters(official:officialChapters,duration:duration) ?? officialChapters
        refreshHighlights()
        let data = info["subtitle"]
        subtitles.prepare(CaptionTrack.read(data["subtitles"].list),preferred:data["lan"].text,
                          saved:nil,muted:mutedByUser || volume == 0)
        resolveOnlineSponsor()
        if let extensionResult {
            subtitles.installExtension(extensionResult,muted:mutedByUser || volume == 0)
        }
    }

    func selectEpisode(_ row:EpisodeGuide.Row) {
        guard let library,let source,owner == library.account?.id,ready,!storySwitching,storyPrompt == nil,
              !audioOnly,(!offline && playlist.isEmpty) || !library.privacy.locked,
              episodeGuide.groups.contains(where:{ group in group.rows.contains(where:{ $0.id == row.id && $0.item.key == row.item.key }) })
        else { return }
        let next = row.part ? original ?? source : row.item
        let cid = row.item.cid
        guard historyScope == library.historyScope else { return }
        start(next,library:library,part:cid > 0 ? cid : nil,continuing:true,cacheOnly:offline,
              selectedEpisode:source.episode == 0 && next.episode == 0 && !portraitPager)
    }

    func changeQuality(_ q:Int,lock:Bool = true) { changeQuality(q,lock:lock,receiver:nil) }
    private func changeQuality(_ q:Int,lock:Bool = true,receiver:UUID?,accepting:WeakPlayback.Offer? = nil,
                               allowStandby:Bool = true) {
        guard ready,!busy,!usingProjection,!compatible,!checkingMP4,let streams,q != quality,!storySwitching,
              !changingLanguage,storyPrompt == nil,!controlsLocked,!offline,!live,!audioOnly,
              !dlna.busy,receiver == dlna.sessionID,let library,library.activeVideo === self,!library.privacy.locked,
              !library.showLogin,owner == library.account?.id,historyScope == library.historyScope,
              let track = codecs.exact(streams,q) else { return }
        guard canStartTrackChange else {
            showFeedback(.message("请等当前音画切换完成后再试","clock"))
            return
        }
        // An accepted banner counts only after the concrete destination
        // and the ordinary track-change guards both succeeded.
        if let accepting {
            guard accepting == weakOffer,accepting.quality == track.id,weakAllowed,
                  let route = weakRoute,route == weakIdentity() else { return }
            learnWeakPlayback(.accepted)
        }
        recovery = SourceRecovery()
        samplePosition()
        let resume = receiver == nil && trackChangePlayIntent
        let position = receiver == nil ? clock : (dlna.confirmedPosition ?? clock)
        automaticVideo?.interrupt()
        initialQualityCheck = nil
        if accepting == nil,receiver == nil,track.id < quality,!weakTracker.dismissed,weakAllowed,
           let route = weakRoute,weakIdentity() == route,weakTracker.recent(weakNow) { learnWeakPlayback(.manual) }
        cancelTierRequest()
        cancelUpgrade()
        if !usesEditedSource,allowStandby,receiver == nil,lock,resume,let currentVideo,
           prepareUpgrade(track,from:currentVideo,streams:streams,explicit:true) { return }
        let previousPair = failurePair
        qualitySwitch.begin(from:currentVideo ?? streams.select(quality),to:track,position:position,autoplay:resume)
        pendingManualQuality = lock ? qualitySwitch.pending?.id : nil
        quality = track.id
        install(track:track,streams:streams,jump:position,autoplay:resume)
        if !lock { rememberAutomaticChange(from:previousPair,streams:streams) }
    }
    func speed(_ value:Float) { selectRate(value,store:true) }
    private func selectRate(_ value:Float,store:Bool,axis:Int? = nil) {
        guard value.isFinite,(0.1...8).contains(value),!live else { return }
        let manual = heldRate.previous == nil && abs(rate-value) > 0.01
        let changed = rate != value
        if axis == nil || changed {
            cancelSpeedGuide()
            heldRate = HeldRate()
            applyRate(value)
            if store { RateChoices.record(value,explicit:true) }
        }
        if let axis,ready {
            let cue = PlayerFeedback.fingerSpeed(value,axis:axis)
            if feedback != cue || hideFeedback != nil { showFeedback(cue,seconds:nil) }
        } else if manual && ready {
            showFeedback(.speed(value,temporary:false,lockable:false),seconds:0.95)
        } else if case .speed = feedback { showFeedback(nil) }
    }
    func moveFingerRate(_ value:Float,axis:Int) {
        guard ready,!controlsLocked,!inPictureInPicture,!usingProjection,
              !storySwitching,storyPrompt == nil,axis == 1 || axis == 2 else { return }
        selectRate(value,store:true,axis:axis)
    }
    func finishFingerRate(cancelled:Bool) {
        guard let cue = feedback,case .fingerSpeed = cue else { return }
        showFeedback(cancelled || inPictureInPicture ? nil : cue,seconds:0.9)
    }
    // This is entered only by an accepted touch. Programmatic speed changes
    // and the native rate observer cannot consume the one-time introduction.
    func beginSpeedGuide() {
        guard let source,ready,!busy,!live,!audioOnly,!controlsLocked,!usingProjection,
              !inPictureInPicture,!requestingPicture,!storySwitching,storyPrompt == nil,error == nil else { return }
        speedGuideTimer?.cancel()
        speedGuideTimer = nil
        speedGuide.begin(ordinary:!portraitPager && !offline && source.episode == 0)
    }
    func cancelSpeedGuide() {
        speedGuideTimer?.cancel()
        speedGuideTimer = nil
        if speedGuide.token != nil { speedGuide = SpeedLockGuide() }
    }
    private func endSpeedGuide() {
        guard let id = speedGuide.end(locked:heldRate.locked) else { return }
        speedGuideTimer?.cancel()
        speedGuideTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(SpeedLockGuide.duration)) } catch { return }
            guard !Task.isCancelled,let self,self.speedGuide.token == id else { return }
            self.speedGuide.expire(id)
            self.speedGuideTimer = nil
        }
    }
    var speedGuideAction:SpeedLockGuide.Action? {
        guard speedGuide.token != nil,let source,ready,!busy,!live,!audioOnly,!usingProjection,
              !controlsLocked,!requestingPicture,!storySwitching,storyPrompt == nil,error == nil,
              !player.isExternalPlaybackActive,!dlna.active,!dlna.busy,
              library?.privacy.locked == false else { return nil }
        return speedGuide.action(pressing:heldRate.pressing,locked:heldRate.locked,
            temporary:feedback?.compactSpeed == true,picture:inPictureInPicture,
            bangumi:!offline && !portraitPager && source.episode > 0)
    }
    func chooseSpeedGuide(_ action:SpeedLockGuide.Action,enable:Bool = false) {
        guard action == speedGuideAction else { return }
        switch action {
        case .offer(let id):
            speedGuideTimer?.cancel()
            speedGuideTimer = nil
            speedGuide.answer(id,enable:enable)
        case .hide(let id):
            speedGuide.hide(id)
            if feedback?.compactSpeed == true { showFeedback(nil) }
        case .unlock:
            releaseSpeed(force:true)
            if UserDefaults.standard.object(forKey:"holdFeedback") as? Bool != false {
                showFeedback(.message(String(format:"解除锁速 · %g×",rate),"lock.open.fill"))
            }
        }
    }
    func pressSpeed(_ value:Float) {
        guard value.isFinite,(0.5...8).contains(value),!heldRate.locked,ready,!live else { return }
        heldRate.begin(rate)
        applyRate(value)
    }
    func lockSpeed() { heldRate.lock() }
    func releaseSpeed(force:Bool = false) {
        let wasPressing = heldRate.pressing
        if force { cancelSpeedGuide() }
        else if wasPressing { endSpeedGuide() }
        if let saved = heldRate.release(force:force) {
            applyRate(saved)
            if feedback?.compactSpeed == true { showFeedback(nil) }
        }
    }
    private func applyRate(_ value:Float) {
        guard rate != value else { return }
        cancelUpgrade()
        suspendWeakPlayback()
        rate = value
        player.defaultRate = rate
        sound.defaultRate = rate
        refreshAudio()
        // Changing speed must not implicitly replay a finished or paused item.
        guard ready,player.rate > 0 else { return }
        player.playImmediately(atRate:rate)
        if sound.rate > 0 && sound.currentItem?.status == .readyToPlay { sound.playImmediately(atRate:rate) }
        else { resumeAlignedSound() }
        updateNowPlaying()
    }
    private func resumeAlignedSound(afterSeek:Bool = false) {
        guard ready,requestedPlay,!interruption.active,displacedIntent == nil,audioHandoff == nil,
              !usingProjection,!dlna.active,!dlna.busy,!player.isExternalPlaybackActive,
              !sleepDeadlinePassed,!queuedAudioPause,hasSeparateAudio,player.timeControlStatus == .playing,
              sound.rate == 0,sound.timeControlStatus == .paused,
              player.currentItem?.status == .readyToPlay,sound.currentItem?.status == .readyToPlay else { return }
        let now = player.currentTime().seconds
        guard now.isFinite,now >= 0,pendingSeek == nil,audioSeek == nil else { return }
        let target = audioTarget(now),actual = sound.currentTime().seconds
        if SoundSync.canResume(video:target,audio:actual,offset:syncOffset,rate:rate,seeking:false) {
            sound.playImmediately(atRate:rate)
        } else if afterSeek,target > 0,actual.isFinite,actual >= 0 {
            // The main timeline may advance past the original point during
            // a slow audio seek. Rejoin it at a common host-clock instant.
            _ = alignRunningSound(starting:true)
        }
    }
    // Also checked at installation. A timer can expire while the old monitor
    // is gone and the new source is still loading.
    private var sleepDeadlinePassed:Bool {
        if let sleepClock { return sleepClock.remaining() <= 0 }
        return countdown.map { $0 <= .now } ?? false
    }
    // Keep the original deadline. Resetting it on a scene callback could
    // invalidate a paused window or postpone a timer during suspension.
    func refreshSleepTimerAfterWake() {
        guard sleepClock != nil,!expireSleepTimer() else { return }
        adjustVolume(0)
    }
    private func expireSleepTimer() -> Bool {
        guard sleepDeadlinePassed else { return false }
        cancelPartSelection()
        cancelLanguageRequest()
        pause()
        finishSleepTimer(atEnd:false)
        return true
    }
    private func clearSleepPrompt() {
        if library?.sleepFinished?.player == iteration { library?.sleepFinished = nil }
    }
    private func finishSleepTimer(atEnd:Bool) {
        discardPendingRemote()
        let elapsed = sleepMinutes
        sleepPausedPlayer = iteration
        setTimer(0)
        guard let library,let source,let historyScope,historyScope == library.historyScope,
              owner == library.account?.id,displacedIntent == nil,
              (audioOnly ? (library.listener === self && library.activeVideo == nil) : library.activeVideo === self) else { return }
        library.sleepFinished = SleepTimer.Finished(player:iteration,session:historyScope.session,
            item:source.key,listening:audioOnly,afterCurrent:atEnd,minutes:elapsed,lateNight:SleepTimer.isLateNightNow())
    }
    func canRepeatSleepTimer(_ event:SleepTimer.Finished) -> Bool {
        guard let library,library.sleepFinished?.id == event.id,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id,
              event.matches(player:iteration,session:library.historyScope.session,item:source?.key),
              event.listening == audioOnly,ready,!busy,error == nil,!playing,!requestedPlay,
              player.rate == 0,sound.rate == 0,audioHandoff == nil,!usingProjection,!dlna.active,!dlna.busy,
              displacedIntent == nil,!interruption.active,storyPrompt == nil,!storySwitching,
              (audioOnly ? (library.listener === self && library.activeVideo == nil) : library.activeVideo === self) else { return false }
        return true
    }
    func repeatSleepTimer(_ event:SleepTimer.Finished) {
        guard UIApplication.shared.applicationState == .active,canRepeatSleepTimer(event) else { return }
        setTimer(event.repeatSetting)
        play()
    }
    // Capture before the detail releases its AVPlayers. Never copy an
    // interruption or an old listener's background-resume permission.
    func sleepForListening(_ item:Media) -> SleepTimer.ListenerTransfer? {
        guard let library,let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              library.activeVideo === self,source?.key == item.key,item.cid > 0,!audioOnly,!live,
              !library.privacy.locked,!library.showLogin,!interruption.active,audioHandoff == nil,
              !inPictureInPicture,!requestingPicture,!usingProjection,!dlna.active,!dlna.busy,
              !player.isExternalPlaybackActive,displacedIntent == nil,!storySwitching,storyPrompt == nil,
              !expireSleepTimer(),library.sleepFinished == nil else { return nil }
        let moving = player.timeControlStatus != .paused || pendingSeek != nil || buffering
        return .init(previous:library.listener.iteration,scope:scope,key:item.key,
            play:requestedPlay && moving,countdown:sleepClock,target:sleepTarget)
    }
    func acceptListeningTimer(_ transfer:SleepTimer.ListenerTransfer) {
        guard audioOnly,let library,ownsMute(library),!library.privacy.locked,!library.showLogin,
              transfer.accepts(player:iteration,scope:library.historyScope,item:source) else { return }
        // The listener's resolver is queued on the main actor. Withdraw its
        // default autoplay here, before it can install even a cached item.
        if !transfer.play { pause() }
        installSleepTimer(transfer.countdown,target:transfer.target)
        _ = expireSleepTimer()
    }
    struct TimerOwner:Equatable {
        let session:UUID
        let scope:HistoryScope
        let media:String
    }
    var timerOwner:TimerOwner? {
        guard let library,let scope = historyScope,let source,ownsMute(library),
              !library.privacy.locked,!library.showLogin,!dlna.active,!dlna.busy else { return nil }
        return .init(session:iteration,scope:scope,media:source.key)
    }
    func selectTimer(_ minutes:Int,from owner:TimerOwner?) {
        guard let owner,owner == timerOwner,UIApplication.shared.applicationState == .active,
              minutes != -1 || (!live && (source?.cid ?? 0) > 0) else { return }
        setTimer(minutes)
    }
    func setTimer(_ minutes: Int) {
        guard (-1...1499).contains(minutes) else { return }
        discardWindowPause()
        clearSleepPrompt()
        installSleepTimer(SleepTimer.Countdown(minutes:minutes),target:minutes == -1 ? SleepTimer.Target(source) : nil)
    }
    private func installSleepTimer(_ clock:SleepTimer.Countdown?,target:SleepTimer.Target?) {
        sleepAlarm?.cancel()
        sleepAlarm = nil
        sleepClock = clock
        countdown = clock.map { Date.now.addingTimeInterval($0.remaining()) }
        sleepMinutes = clock?.minutes
        sleepTarget = target
        adjustVolume(0)
        guard let clock else { return }
        let token = iteration
        // Tick may be absent during initial resolution, recovery, a call
        // or a paused background item. The deadline still belongs to it.
        sleepAlarm = Task { @MainActor [weak self] in
            do { try await Task.sleep(until:clock.end,clock:ContinuousClock()) }
            catch { return }
            guard let self,!Task.isCancelled,self.iteration == token,self.sleepClock == clock else { return }
            _ = self.expireSleepTimer()
        }
    }
    func adjustVolume(_ delta:Float) {
        volume = min(1,max(0,volume+delta))
        applyVolume(sleepClock?.gain(enabled:fadeEnabled,configured:fadeSeconds) ?? 1)
    }
    private func applyVolume(_ factor:Float) {
        let output = PlayerMuteSession.gain(volume,fade:factor*bluetoothFactor,temporaryMute:sponsorMuted)
        player.volume = output
        sound.volume = output
    }
    private func applySponsorMute() {
        let current = sponsorCursor.shouldMute ? sponsorSegments.first { sponsorCursor.muted.contains($0.identity) } : nil
        if current != sponsorMutedRow { sponsorMutedRow = current }
        guard sponsorMuted != sponsorCursor.shouldMute else { return }
        sponsorMuted = sponsorCursor.shouldMute
        adjustVolume(0)
    }
    func play() { startPlaying(restartAtEnd:true) }
    private func startPlaying(restartAtEnd:Bool,
                              restoringAudio:(route:PlayerRouteAudioPolicy,grant:PlaybackAudioHandoff)? = nil,
                              portraitResume:PortraitMainPlayerSyncPolicy.Inactivity? = nil,
                              confirmedOutput:PlaybackAudioHandoff.Manual.Action? = nil) {
        portraitPause = nil
        // A manual Play may beat the callback for a route already selected.
        resolveBluetoothLoss(AVAudioSession.sharedInstance().currentRoute)
        if bluetoothResume.waitingForOutput { cancelBluetoothResume() }
        castReturnIntent &+= 1
        guard !expireSleepTimer() else { return }
        if let grant = audioHandoff {
            // A pending seek or native Play action must pass through the
            // same authorization and route checks as an OS callback.
            if !interruption.active,grant.authorizedAt != nil { resumeAudioHandoff(grant) }
            return
        }
        receiverHandoff = nil
        discardWindowPause()
        cachedAdvance?.cancel(); cachedAdvance = nil
        guard displacedIntent == nil else { return }
        if playbackWindow == .background,
           !sessionExit(.read()).keepAudio(pictureActive:inPictureInPicture,pictureRequested:requestingPicture) {
            requestedPlay = false
            return
        }
        if audioOnly,let library {
            if let current = library.mini { library.closeMini(current) }
            else if let active = library.activeVideo,active !== self { return }
        }
        guard ready else {
            if busy,!interruption.active,error == nil { requestedPlay = true }
            return
        }
        if outgoingFailure != nil {
            if !interruption.active { requestedPlay = true }
            return
        }
        if restartAtEnd,var pending = partSelection,pending.origin == partOrigin,
           pending.resumeAfterEnd(command:castReturnIntent) {
            partSelection = pending
            return
        }
        invalidateFoldPause()
        let pauseAtActivation = audioPauseRevision
        let reactivating = restoringAudio != nil || interruption.active
        let session = AVAudioSession.sharedInstance()
        do {
            // The preference may have changed during a call. Re-read it
            // before activation; never play through a failed activation.
            try PlaybackAudioFocus.configure(session,music:audioOnly)
            try session.setActive(true)
        } catch {
            pause()
            notice = reactivating ? "音频中断结束后未能恢复，请点播放重试" : "暂时无法启用音频，请稍后重试"
            return
        }
        guard pauseAtActivation == audioPauseRevision else { return }
        if let confirmedOutput,audioContinueAction != confirmedOutput {
            // Activating the audio session may have selected a new device.
            // Never apply a tap naming headphones to a newly active speaker.
            if Self.policyForOutput(session) != routeAudio.route { updateRoute(session) }
            return
        }
        if let portraitResume,!portraitResume.permits(portraitPauseOwner,now:.now) {
            pause()
            return
        }
        if reactivating {
            // A synchronous activation can itself deliver route and focus
            // changes. Only a manual start can clear a previous suppression.
            if restoringAudio == nil { interruption = PlaybackInterruption() }
            updateRoute(session)
            if let (route,grant) = restoringAudio {
                let output = Self.policyForOutput(session)
                let valid = !interruption.active && audioHandoff == nil && !queuedAudioPause &&
                    pauseAtActivation == audioPauseRevision && handoffItemsReady &&
                    !sleepDeadlinePassed && error == nil && !usingProjection
                let advice = grant.decision(owner:audioHandoffOwner,output:output,valid:valid,
                                            now:ProcessInfo.processInfo.systemUptime)
                guard output == route,advice == .resume || advice == .fade else {
                    pause()
                    if !queuedAudioPause { offerAudioContinue(grant.owner,.changed) }
                    return
                }
            }
            syncToPicture()
        }
        inheritMute()
        clearSleepPrompt()
        sleepPausedPlayer = nil
        if remoteSession == nil { configureRemote() }
        if bluetoothResume.pending,library?.privacy.locked != false { pause(); return }
        manualAudio = nil
        requestedPlay = true
        resumeBluetoothIfNeeded()
        if restoringAudio?.route.output == .bluetooth,let target = bluetoothTarget {
            beginBluetoothFade(target:target,source:.call)
        }
        if restartAtEnd,!live,duration > 0,clock >= duration - min(0.2,duration * 0.2) {
            movePlayhead(0,automatic:false,replay:true)
        }
        player.defaultRate = rate
        sound.defaultRate = rate
        #if DEBUG && targetEnvironment(simulator)
        playCommands += 1
        #endif
        player.playImmediately(atRate: rate)
        resumeAlignedSound()
        playing = true
        updateNowPlaying()
    }
    func pause() {
        endParallelRead()
        // The outgoing item can already be paused at its end. Publish this
        // explicit Pause on the incoming selection as well, so the button
        // and the eventual handoff see the same command.
        if !reportingEnd,partSelection != nil { partSelection?.play = false }
        deferredLoopEnd = nil
        retryPoint?.play = false
        manualAudio = nil
        portraitPause = nil
        audioPauseRevision &+= 1
        cancelPremiumStart()
        cancelUpgrade(preservingManual:true)
        castReturnIntent &+= 1
        receiverHandoff = nil
        portraitEndIntent = false
        clearScreenMove()
        previewOwner = nil
        discardWindowPause()
        cachedAdvance?.cancel(); cachedAdvance = nil
        if preheated == nil || duration-clock > 1 { cancelPreheat() }
        if storyPrompt != nil || storySwitching { storyPauseVersion &+= 1 }
        vibration.pause()
        invalidateFoldPause()
        interruption.cancelResume()
        cancelAudioHandoff()
        videoWatch.interrupt(); audioWatch.interrupt()
        mainDeadline.interrupt(); soundDeadline.interrupt()
        resetStallNotice()
        requestedPlay = false
        seekWaiting = false
        player.pause()
        sound.pause()
        cancelBluetoothResume()
        samplePosition()
        alignPausedSound()
        playing = false
        buffering = false
        if ready { updateNowPlaying() }
        updateHeartbeat(flush:true)
        save()
    }
    private var incomingPartWantsPlay:Bool {
        guard let pending = partSelection,pending.origin == partOrigin else { return false }
        return pending.autoplay(command:castReturnIntent,running:trackChangePlayIntent)
    }
    var toggleWillPause:Bool {
        if incomingPartWantsPlay { return true }
        if busy,!ready,ordinaryLoad,!dlna.active,!usingProjection,error == nil {
            return audioHandoff != nil || tapPlaybackIntent
        }
        return audioHandoff != nil || PlayerTap.shouldPause(intended:tapPlaybackIntent,playing:playing,buffering:buffering)
    }
    func toggle() {
        if let state = issueSample { playbackIssues.record(toggleWillPause ? .pause : .play,sample:state) }
        if toggleWillPause {
            pause()
            #if DEBUG && targetEnvironment(simulator)
            if inlineProbe { manualPosition = player.currentTime().seconds }
            #endif
        } else { play() }
    }
    // A new part owns its own cursor, draft and request. Library edits only refresh local rows.
    @ObservationIgnored private var sponsorInference = SponsorInference()
    @ObservationIgnored private var sponsorInput:(target:SponsorDraftTarget,library:LocalSponsorLibrary,backup:[SponsorSegment])?
    @ObservationIgnored private var sponsorAI:Task<Void,Never>?
    @ObservationIgnored private var requestedSponsorAI = false
    @ObservationIgnored private var sponsorCaptionJob:Task<Void,Never>?
    @ObservationIgnored private var sponsorCaptionTrack:CaptionTrack?
    @ObservationIgnored private var sponsorSocialJob:Task<Void,Never>?
    private func resetSponsorInference() {
        sponsorSocialJob?.cancel()
        sponsorSocialJob = nil
        sponsorCaptionJob?.cancel()
        sponsorCaptionJob = nil
        sponsorCaptionTrack = nil
        sponsorAI?.cancel()
        sponsorAI = nil
        requestedSponsorAI = false
        sponsorInput = nil
        sponsorInference = SponsorInference()
    }

    func acceptSponsorOutline(_ outline:[VideoNoteOutline],for visit:VideoSummaryPolicy.Visit) {
        guard !offline,!live,let library,!library.privacy.locked,
              visit.owns(source,seat:seat.detail,scope:library.historyScope,loggedIn:library.account?.id),
              sponsorConfig.localEnabled,sponsorConfig.localAutoDetectEnabled != false,
              sponsorConfig.localDetectAiSummaryEnabled != false else { return }
        sponsorAI?.cancel()
        sponsorAI = nil
        sponsorInference.outline = outline
        resolveOnlineSponsor()
    }

    private func resolveOnlineSponsor() {
        guard !offline,!live,let input = sponsorInput,input.target == draftTarget,let item = source,
              historyScope == library?.historyScope,sponsorConfig.enabled else { return }
        let config = sponsorConfig
        let library = input.library
        let visible = library.visible(remoteSegments,for:item,config:config)
        var local = config.localEnabled ? library.query(item,duration:duration) : []
        if visible.isEmpty,config.localEnabled { local += input.backup }
        if visible.isEmpty,config.localEnabled,config.localAutoDetectEnabled != false {
            let inferred = sponsorInference.rows(official:officialChapters,duration:duration,config:config)
            local += library.visible(inferred,for:item,config:config)
            requestSponsorOutline(item,target:input.target)
            requestSponsorCaptions(input.target)
            requestSponsorSocial(item,target:input.target)
        }
        let next = SponsorResolution.segments(remote:visible,local:local,config:config,duration:duration)
        if next != sponsorSegments || next.isEmpty { publishSponsorRows(next) }
    }

    private func requestSponsorSocial(_ item:Media,target:SponsorDraftTarget) {
        guard sponsorSocialJob == nil,item.kind == .video,item.episode == 0,
              !audioOnly,!offline,!live,!UserDefaults.standard.bool(forKey:"privateMode"),
              let scope = historyScope,let library,!library.privacy.locked else { return }
        let comments = sponsorConfig.localDetectCommentsEnabled != false && item.aid > 0
        let bulletID = sponsorConfig.localDetectDanmakuEnabled != false ? permittedBulletSource : nil
        guard comments || bulletID != nil else { return }
        let token = iteration,config = sponsorConfig,length = duration
        let plan = postLoad
        sponsorSocialJob = Task { @MainActor [weak self,weak library] in
            func current() -> Bool {
                guard let self,let library,!Task.isCancelled,!library.privacy.locked,
                      self.iteration == token,self.draftTarget == target,self.historyScope == scope,
                      self.sponsorConfig == config,!self.offline,!self.live,!self.audioOnly,
                      !UserDefaults.standard.bool(forKey:"privateMode"),
                      scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return false }
                return true
            }
            do { try await plan.wait(.extensions) } catch { return }
            guard current() else { return }
            let params = ["oid":String(item.aid),"type":"1","pn":"1","ps":"20","sort":"1"]
            let data:Wire?
            if comments { data = try? await Service.shared.scopedRequest(.getReplyListLegacy,params,scope:scope) }
            else { data = nil }
            guard current() else { return }
            let worker = Task.detached(priority:.utility) {
                SponsorSocial.comments(data ?? Wire(),duration:length)
            }
            let response = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
            guard current() else { return }
            self?.sponsorInference.socialHits = response.segments
            self?.resolveOnlineSponsor()
            guard let bulletID,!bulletID.offline else { return }
            let indices = SponsorSocial.indices(length)
            var cues = [SponsorSocial.Cue]()
            for offset in stride(from:0,to:indices.count,by:3) {
                guard current(),self?.permittedBulletSource == bulletID else { return }
                let batch = Array(indices.dropFirst(offset).prefix(3))
                let cache = self?.bulletWindow.sponsorCache(bulletID,indices:batch) ?? [:]
                let next = await Danmaku.sponsorBatch(batch,cached:cache,cid:bulletID.cid,scope:scope)
                guard !next.stop,current(),self?.permittedBulletSource == bulletID else { return }
                cues += next.rows
            }
            let scanner = Task.detached(priority:.utility) { [cues] in response.bullets(cues,duration:length) }
            let hits = await withTaskCancellationHandler(operation:{ await scanner.value },onCancel:{ scanner.cancel() })
            guard current(),self?.permittedBulletSource == bulletID,!hits.isEmpty else { return }
            self?.sponsorInference.socialHits = response.segments + hits
            self?.resolveOnlineSponsor()
        }
    }

    private func requestSponsorCaptions(_ target:SponsorDraftTarget) {
        guard sponsorConfig.localDetectSubtitlesEnabled != false,subtitles.initialized,
              let track = SponsorInference.preferredTrack(subtitles.tracks),track != sponsorCaptionTrack,
              !audioOnly,!offline,!live,!UserDefaults.standard.bool(forKey:"privateMode"),
              let scope = historyScope,let library,!library.privacy.locked else { return }
        let token = iteration,session = subtitles.identity,config = sponsorConfig,length = duration
        sponsorCaptionJob?.cancel()
        sponsorCaptionTrack = track
        sponsorInference.captionHits = []
        let plan = postLoad
        sponsorCaptionJob = Task { @MainActor [weak self,weak library] in
            func current() -> Bool {
                guard let self,let library,!Task.isCancelled,!library.privacy.locked,
                      self.sponsorCaptionTrack == track,self.subtitles.identity == session,
                      self.iteration == token,self.draftTarget == target,self.historyScope == scope,
                      self.sponsorConfig == config,!self.offline,!self.live,!self.audioOnly,
                      !UserDefaults.standard.bool(forKey:"privateMode"),
                      scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return false }
                return true
            }
            // Let an already selected subtitle track load first. Never switch
            // the displayed language, consume an import, or apply a user offset.
            do { try await plan.wait(.extensions) } catch { return }
            while current(),self?.subtitles.busy == true {
                do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
            }
            guard current(),let available = self?.subtitles.rows(track) else { return }
            let cues:[Subtitle]
            if !available.isEmpty { cues = available }
            else if let fetched = try? await Service.shared.captionLines(track) { cues = fetched }
            else { return }
            guard current() else { return }
            let worker = Task.detached(priority:.utility) { SponsorInference.subtitles(cues,duration:length) }
            let result = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
            guard current() else { return }
            self?.sponsorInference.captionHits = result
            self?.resolveOnlineSponsor()
        }
    }

    private func requestSponsorOutline(_ item:Media,target:SponsorDraftTarget) {
        guard !requestedSponsorAI,sponsorInference.outline == nil,sponsorConfig.localDetectAiSummaryEnabled != false,
              let scope = historyScope,let library,!library.privacy.locked,library.account != nil,
              !UserDefaults.standard.bool(forKey:"privateMode"),item.aid > 0,item.mid > 0,
              item.kind == .video,item.episode == 0,!audioOnly else { return }
        requestedSponsorAI = true
        let token = iteration,config = sponsorConfig
        let plan = postLoad
        sponsorAI = Task { @MainActor [weak self,weak library] in
            func current() -> Bool {
                guard let self,let library,!Task.isCancelled,!library.privacy.locked,
                      !UserDefaults.standard.bool(forKey:"privateMode"),
                      self.iteration == token,self.draftTarget == target,self.historyScope == scope,
                      scope.accepts(library.historyScope,loggedIn:library.account?.id),
                      self.sponsorConfig == config,self.sponsorInference.outline == nil,
                      !self.offline,!self.live,!self.audioOnly else { return false }
                return true
            }
            do { try await plan.wait(.extensions) } catch { return }
            guard current() else { return }
            let fields = ["bvid":item.bv,"cid":String(item.cid),"up_mid":String(item.mid)]
            guard let data = try? await Service.shared.scopedRequest(.getAiConclusion,fields,scope:scope,signed:true),
                  current(),case .available(let value) = VideoSummaryPolicy.response(data) else { return }
            self?.sponsorInference.outline = value.outline
            self?.resolveOnlineSponsor()
        }
    }

    private func currentPartReload(_ item:Media) -> PartReload? {
        guard let reload = pendingPartReload,let library,!library.privacy.locked,!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode"),!audioOnly,!live,
              reload.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              reload.target == draftTarget,item.kind == .video,item.episode == 0,item.interactive != true,
              item.bv == reload.target.bv,item.cid == reload.target.cid,
              (PlayerRestart.position(reload.position,duration:duration) ?? 0) > 0 else { return nil }
        return reload
    }
    private func resumeSponsorSource(at time:Double) {
        sponsorMarker = nil
        sponsorCursor.installSource(at:time,now:ProcessInfo.processInfo.systemUptime,
                                    rows:sponsorSegments,config:sponsorPlaybackConfig)
        applySponsorMute()
    }
    private func loadSponsorSegments(_ item: Media) {
        resetSponsorInference()
        let reload = currentPartReload(item)
        if let reload {
            abLoop = AbLoopPolicy.restored(reload.loop,duration:duration)
        } else { pendingPartReload = nil }
        sponsorCursor = reload?.cursor ?? SponsorCursor()
        sponsorMemory = SponsorDraftMemory()
        remoteSegments = []
        applySponsorMute()
        refreshSponsor(reloadRemote:true)
    }
    func refreshSponsor(reloadRemote:Bool = false) {
        sponsorWork?.cancel()
        let config = SponsorBlock.config()
        let changed = sponsorConfig != config
        // A local library update during the initial community read may
        // cancel the task, but it must not drop the outstanding read.
        if reloadRemote || changed { dismissSponsorSkip() }
        if changed,pendingPartReload != nil {
            pendingPartReload?.cursor = SponsorCursor()
            sponsorCursor = SponsorCursor()
        }
        sponsorConfig = config
        sponsorInput = nil
        if changed { resetSponsorInference() }
        invalidateSponsorFeedback()
        applySponsorWhitelist(false)
        sponsorMarker = nil
        sponsorTracks = []
        sponsorSegments = []
        guard let item = source,let context = draftTarget,config.enabled,!live else {
            dismissSponsorSkip()
            sponsorFetchPending = false
            sponsorCursor = SponsorCursor()
            applySponsorMute()
            return
        }
        sponsorCursor.prepareRefresh(for:context)
        applySponsorMute()
        let categories = SponsorBlock.categories.map(\.key).filter { config.behavior($0) != .disabled }
        let readRemote = config.canReadServer(offline:offline) && !categories.isEmpty
        let fetch = readRemote && (reloadRemote || changed || sponsorFetchPending)
        sponsorFetchPending = fetch
        // Restarting an interrupted first read must keep any submission
        // acknowledged while that read was pending. A real reload resets it.
        if reloadRemote || changed || !readRemote { remoteSegments = [] }
        let postedDuringRead = fetch ? remoteSegments : []
        let token = iteration
        let cached = offline ? localCopy : nil
        let plan = postLoad
        sponsorWork = Task { [weak self] in
            if fetch {
                do { try await plan.wait(.extensions) } catch { return }
                guard !Task.isCancelled,self?.postLoad == plan,self?.iteration == token,
                      self?.draftTarget == context,self?.sponsorConfig == config else { return }
                let bases = config.readServers
                let rows = await SponsorBlockClient.fetch(bases:bases,bvid:item.bv,cid:item.cid,categories:categories)
                guard !Task.isCancelled,self?.iteration == token,self?.draftTarget == context,
                      self?.sponsorConfig == config else { return }
                self?.sponsorFetchPending = false
                let fetched = Set(rows.map(\.identity))
                self?.remoteSegments = rows + postedDuringRead.filter { !fetched.contains($0.identity) }
            }
            var library = LocalSponsorLibrary()
            if config.localEnabled || item.mid > 0 {
                do { library = try await SponsorStore.shared.read() }
                catch {
                    if !Task.isCancelled,self?.draftTarget == context { self?.notice = "本地片段库读取失败，已保留原文件" }
                }
            }
            guard let self,!Task.isCancelled,self.iteration == token,self.draftTarget == context,
                  self.sponsorConfig == config else { return }
            if library.isWhitelisted(item.mid) { self.applySponsorWhitelist(true) }
            let rows:[SponsorSegment]
            if let cached {
                rows = await CacheTransfer.offlineSponsor(cached,config:config,library:library,duration:self.duration)
                guard !Task.isCancelled,self.iteration == token,self.draftTarget == context,self.offline,
                      self.localCopy?.id == cached.id,self.sponsorConfig == config else { return }
            } else {
                let first = self.parts.first?.id == item.cid
                let backup = (try? await SponsorCommunityBackup.shared.playback(item,
                    remote:self.remoteSegments,library:library,config:config,firstPart:first)) ?? []
                guard !Task.isCancelled,self.iteration == token,self.draftTarget == context,
                      self.sponsorConfig == config,!self.offline else { return }
                self.sponsorInput = (context,library,backup)
                self.resolveOnlineSponsor()
                return
            }
            self.publishSponsorRows(rows)
        }
    }
    private func publishSponsorRows(_ rows:[SponsorSegment]) {
        if rows != sponsorSegments { invalidateSponsorFeedback() }
        sponsorSegments = rows
        if let sponsorMarker,!rows.contains(sponsorMarker) { self.sponsorMarker = nil }
        if let lastSponsorSkip,!rows.contains(lastSponsorSkip) { dismissSponsorSkip() }
        sponsorColors = sponsorConfig.markerColors
        sponsorTracks = sponsorConfig.progressRows(rows)
        let position = ready ? clock : (pendingPartReload?.position ?? clock)
        sponsorCursor.replaceRows(at:position,rows:rows,config:sponsorPlaybackConfig)
        // Reevaluate volume on a late catalog, without spending a skip.
        _ = sponsorCursor.update(position,rows:rows,config:sponsorPlaybackConfig,advancing:false)
        applySponsorMute()
    }
    // VideoAbLoopPolicy: A/B points survive track switches but not a new video.
    private var scrubbingTimeline:Bool { bulletScrubbing || dragPreview != nil }
    private var loopSample:(position:Int,duration:Int)? {
        guard ready,!busy,!live,error == nil,previewOwner == nil,!scrubbingTimeline,partSelection == nil,
              !storySwitching,storyPrompt == nil,!usingProjection,!dlna.active,!dlna.busy,
              let position = AbLoopPolicy.point(actual:player.currentTime().seconds,displayed:clock,
                                                seeking:pendingSeek != nil) else { return nil }
        let total = player.currentItem?.duration.seconds ?? .nan
        let length = AbLoopPolicy.point(actual:total > 0 ? total : .nan,displayed:duration,seeking:false) ?? 0
        return (position,length)
    }
    private func handleLoopBoundary(ended:Bool) -> Bool {
        guard abLoop.isActive,!afterCurrent,partSelection == nil,previewOwner == nil,!live,
              !usingProjection,!dlna.active,!dlna.busy,!storySwitching,storyPrompt == nil else { return false }
        guard ready,error == nil,!interruption.active,displacedIntent == nil,!queuedAudioPause,
              !sleepDeadlinePassed,audioHandoff == nil,let library,!library.privacy.locked,
              historyScope == library.historyScope,owner == library.account?.id,
              (audioOnly ? library.listener === self : library.activeVideo === self) else { return ended }
        let total = player.currentItem?.duration.seconds ?? .nan
        let length = total.isFinite && total > 0 ? total : duration
        let position = ended ? player.currentTime().seconds : clock
        let moving = ended ? tapPlaybackIntent : player.timeControlStatus == .playing && player.rate > 0
        switch AbLoopPolicy.boundary(abLoop,position:position,duration:length,ended:ended,
                                     playing:moving,scrubbing:scrubbingTimeline,
                                     pending:pendingSeek == nil ? nil : clock) {
        case .none:return false
        case .ignoreEnd:return true
        case .waitForFinger:
            // A committed drag advances seekRevision. Only a cancelled drag
            // may let this end event return to A on the following tick.
            deferredLoopEnd = .init(pair:failurePair,seek:seekRevision,loop:abLoop)
            return true
        case .rewind(let start):
            movePlayhead(start,automatic:false,looping:true)
            if ended,tapPlaybackIntent { startPlaying(restartAtEnd:false) }
            return true
        }
    }
    func setLoopA() {
        guard let sample = loopSample else { return }
        deferredLoopEnd = nil
        abLoop = AbLoopPolicy.setA(abLoop,positionMs:sample.position,durationMs:sample.duration)
        notice = "已设 A " + AbLoopPolicy.time(abLoop.aMs ?? 0)
    }
    func setLoopB() {
        guard let sample = loopSample else { return }
        let next = AbLoopPolicy.setB(abLoop,positionMs:sample.position,durationMs:sample.duration)
        guard next != abLoop else { notice = "AB 两点至少间隔 0.5 秒"; return }
        abLoop = next
        dismissSponsorSkip()
        if let start = next.aMs { movePlayhead(Double(start)/1000,automatic:false,looping:true) }
        notice = "AB 循环 " + AbLoopPolicy.summary(next)
    }
    func clearLoop() {
        deferredLoopEnd = nil
        abLoop = AbLoop()
        notice = "已关闭 AB 循环"
    }
    func supplementSponsor(for expected:SponsorDraftTarget,config:SponsorBlockConfig) async throws -> String {
        guard offline,expected == draftTarget,let cached = localCopy,let library,!library.privacy.locked,
              !UserDefaults.standard.bool(forKey:"privateMode"),config == SponsorBlock.config(),
              library.stored.contains(where:{ $0.id == cached.id && $0.createdAt == cached.createdAt }) else {
            throw Failure("无法识别当前分 P，未请求空降片段")
        }
        let token = iteration
        let wifi = UserDefaults.standard.bool(forKey:"cacheWifi")
        let data = try await CacheTransfer.supplement(cached,config:config,wifi:wifi)
        try Task.checkCancellation()
        guard offline,iteration == token,draftTarget == expected,localCopy?.id == cached.id,
              config == SponsorBlock.config(),!library.privacy.locked,!UserDefaults.standard.bool(forKey:"privateMode"),
              wifi == UserDefaults.standard.bool(forKey:"cacheWifi"),
              let index = library.stored.firstIndex(where:{ $0.id == cached.id }),
              library.stored[index].createdAt == cached.createdAt else { throw CancellationError() }
        guard let data else { return "当前服务器的空降片段已保存在本机" }
        localCopy = try CacheTransfer.installSponsor(data,for:cached,current:library.stored[index],config:config) { saved in
            var next = library.stored
            next[index] = saved
            try LibraryFiles.write(next,name:"offline.json")
            library.stored = next
        }
        refreshSponsor()
        return "本集空降数据已保存"
    }

    private func sponsorContext(_ target:SponsorDraftTarget,revision:UUID,config:SponsorBlockConfig) -> Bool {
        guard revision == sponsorFeedback.revision,draftTarget == target,sponsorConfig == config,
              config.enabled,config == SponsorBlock.config(),let library,library.activeVideo === self,
              !library.privacy.locked,!library.showLogin,owner == library.account?.id,
              let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !live,!audioOnly,partSelection == nil,!storySwitching else { return false }
        return true
    }
    // Unlike a community downvote, hiding a cached row is a local edit.
    func hideCachedSponsor(_ row:SponsorSegment,for expected:SponsorDraftTarget?,revision:UUID) {
        guard let expected,row.canHideCached(sponsorConfig,offline:offline) else { return }
        _ = editSponsor(.vote(false),row:row,target:expected,config:sponsorConfig,revision:revision)
    }
    @discardableResult
    func changeSponsorCategory(_ row:SponsorSegment,to category:String,for expected:SponsorDraftTarget?,
                               settings:SponsorBlockConfig,revision:UUID) -> Bool {
        guard let expected,SponsorSegmentInfo(row:row,behavior:settings.behavior(row)).categories(offline:offline)
                .contains(where:{ $0.key == category }) else { return false }
        return editSponsor(.category(category),row:row,target:expected,config:settings,revision:revision)
    }
    func voteSponsor(_ up:Bool,row:SponsorSegment,revision:UUID) -> Bool {
        guard let target = draftTarget,row.allowsFeedback(offline:offline) else { return false }
        return editSponsor(.vote(up),row:row,target:target,config:sponsorConfig,revision:revision)
    }
    private func editSponsor(_ action:SponsorFeedbackAction,row:SponsorSegment,target:SponsorDraftTarget,
                             config:SponsorBlockConfig,revision:UUID) -> Bool {
        guard UIApplication.shared.applicationState == .active,let item = source,
              sponsorContext(target,revision:revision,config:config),sponsorSegments.contains(row) else { return false }
        let cached = offline && row.canHideCached(config,offline:true) && action == .vote(false)
        if !row.local && !cached {
            return submitSponsorFeedback(action,row:row,target:target,config:config)
        }
        guard config.localEnabled,let ticket = sponsorFeedback.begin(target:target,playback:iteration) else { return false }
        let length = duration
        let mayCopyExplanation = !UserDefaults.standard.bool(forKey:"privateMode")
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sponsorFeedback.end(ticket) }
            func current() -> Bool {
                !Task.isCancelled && self.sponsorContext(target,revision:revision,config:config) &&
                    self.sponsorFeedback.accepts(ticket,target:self.draftTarget,playback:self.iteration) &&
                    self.sponsorSegments.contains(row)
            }
            guard current(),UIApplication.shared.applicationState == .active else { return }
            do {
                try await SponsorStore.shared.edit { store,now in
                    let keepNote = mayCopyExplanation && !UserDefaults.standard.bool(forKey:"privateMode")
                    switch action {
                    case .category(let category):
                        try store.correct(row,category:category,item:item,duration:length,now:now,
                                          preserveNote:keepNote)
                    case .vote(false):
                        store.suppress(row,for:item,now:now)
                    case .vote(true):
                        let point = row.action == "poi"
                        let draft = SponsorSegmentDraft(startMs:row.startMs,endMs:point ? row.startMs : row.endMs,
                            category:point ? "poi_highlight" : row.category,actionType:row.action)
                        try store.save([draft],for:item,duration:length,now:now,confirm:true,
                                       note:keepNote ? row.note : "")
                    }
                }
                guard current() else { return }
                self.refreshSponsor()
                switch action {
                case .category:self.notice = "已更新本地片段类别"
                case .vote(let up):self.notice = up ? "已在本机确认片段" : "已在本机屏蔽片段"
                }
            } catch { if current() { self.notice = error.localizedDescription } }
        }
        return true
    }

    private func currentCommunityRow(_ row:SponsorSegment) -> Bool {
        !offline && !row.local && SponsorFeedbackSession.current(row,in:sponsorSegments,remote:remoteSegments,
            duration:duration,privateMode:UserDefaults.standard.bool(forKey:"privateMode"))
    }
    private func allowsSponsorFeedback(_ ticket:SponsorFeedbackSession.Ticket,row:SponsorSegment,
                                       config:SponsorBlockConfig) -> Bool {
        sponsorFeedback.accepts(ticket,target:draftTarget,playback:iteration) &&
            sponsorContext(ticket.target,revision:ticket.revision,config:config) && currentCommunityRow(row)
    }
    private func submitSponsorFeedback(_ action:SponsorFeedbackAction,row:SponsorSegment,
                                       target:SponsorDraftTarget,config:SponsorBlockConfig) -> Bool {
        guard currentCommunityRow(row),
              let request = SponsorBlockClient.feedbackRequest(action,row:row,config:config,offline:offline) else {
            notice = UserDefaults.standard.bool(forKey:"privateMode") ? "无痕模式下不发送社区反馈" :
                "无法确认片段来源，请刷新社区片段后再试"
            return false
        }
        guard let ticket = sponsorFeedback.begin(target:target,playback:iteration) else {
            notice = "上一条片段反馈正在提交，请稍候"
            return false
        }
        let reviewed = sponsorPrompt(.offer)
        // Owned by the playback, not the sheet. Dismissing a menu does not
        // cancel an accepted write or schedule another copy of its POST.
        Task { @MainActor [weak self] in
            defer { self?.sponsorFeedback.end(ticket) }
            guard !Task.isCancelled,UIApplication.shared.applicationState == .active,
                  self?.allowsSponsorFeedback(ticket,row:row,config:config) == true else { return }
            let progress = "正在提交" + action.title
            self?.notice = progress
            let message:String
            do {
                _ = try await SponsorSegmentLoader.shared.write(request,kind:.feedback)
                guard let self,!Task.isCancelled,self.allowsSponsorFeedback(ticket,row:row,config:config) else { return }
                if action == .vote(false),let reviewed,reviewed.row == row {
                    self.performSponsor(.watch,prompt:reviewed)
                }
                message = "已提交" + action.title
            } catch {
                guard let self,!Task.isCancelled,self.allowsSponsorFeedback(ticket,row:row,config:config) else { return }
                message = action.failure(error)
            }
            guard let self else { return }
            self.sponsorFeedback.record(message,for:row,ticket:ticket)
            if self.notice == nil || self.notice == progress { self.notice = message }
        }
        return true
    }
    // Live quality switch reloads the same room with the requested qn.
    func switchLiveQuality(_ qn:Int) { requestLiveQuality(qn,recovery:false) }
    private func selectLiveRoute(_ resolved:LiveResolved,index:Int,url:Int) {
        let active = resolved.candidates[index]
        liveResolved = resolved
        liveLine = index
        liveURLIndex = url
        liveQuality = active.reportedQuality ? active.currentQuality : 0
        liveQualities = active.qualityList
    }
    private func requestLiveQuality(_ qn:Int,recovery:Bool) {
        guard live,let input = source,input.room > 0,qn > 0,
              let scope = historyScope,let library,scope == library.historyScope,
              library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              !dlna.active,!dlna.busy,!usingProjection,!player.isExternalPlaybackActive else { return }
        let visit = iteration,pair = failurePair,route = outputRevision,ticket = UUID()
        liveRequest?.cancel()
        liveTicket = ticket
        liveRequest = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.liveTicket == ticket { self.liveTicket = nil; self.liveRequest = nil }
            }
            func owns() -> Bool {
                !Task.isCancelled && self.liveTicket == ticket && self.iteration == visit &&
                self.live && self.source?.room == input.room && self.source?.key == input.key &&
                self.failurePair == pair && self.outputRevision == route &&
                self.historyScope == scope && scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
                library.activeVideo === self && !library.privacy.locked && !library.showLogin &&
                !self.dlna.active && !self.dlna.busy && !self.usingProjection && !self.player.isExternalPlaybackActive
            }
            do {
                guard owns() else { return }
                let reply = try await Service.shared.livePlayback(room:input.room,quality:qn)
                guard owns() else { return }
                let resolved = reply.playerDirectory()
                guard let pick = resolved.choose(preference:UserDefaults.standard.string(forKey:"liveLine"),
                                                 exact:recovery ? nil : qn),
                      let url = pick.play.secureURL else { throw Failure("该直播间没有返回所选清晰度的可用 HLS 线路") }
                let play = self.requestedPlay
                self.liveRequest = nil
                self.liveTicket = nil
                self.selectLiveRoute(resolved,index:pick.candidate,url:pick.url)
                self.liveProbes = [:]
                self.seedLiveProbes(resolved.candidates)
                if !recovery {
                    self.liveBudget = LiveReloadBudget()
                    UserDefaults.standard.set(qn,forKey:"liveQuality")
                }
                self.install(video:url,audio:nil,jump:0,autoplay:play)
                self.notice = recovery ? "正在重新连接直播" : "正在切换至 " + LiveQuality.label(self.liveQuality)
            } catch {
                guard owns() else { return }
                if recovery { self.finishRecovery("直播流恢复失败，请稍后重试",code:(error as? Failure)?.code ?? 0) }
                else { self.notice = (error as? Failure)?.message ?? "无法切换清晰度，保留原线路" }
            }
        }
    }
    private func seedLiveProbes(_ candidates:[LiveCandidate]) {
        var rows:[String:LiveProbe] = [:]
        for candidate in candidates where candidate.protocolName.contains("hls") {
            for url in candidate.urls.prefix(2) {
                let host = Live.host(url)
                guard !host.isEmpty,rows[host] == nil,
                      let saved = UserDefaults.standard.object(forKey:"liveLatency." + host) as? Int,
                      saved > 0 else { continue }
                rows[host] = LiveProbe(reachable:true,latencyMS:Double(saved))
            }
        }
        liveProbes = rows
    }
    // Probe every HLS URL once and keep the fastest reachable host per candidate.
    func probeLiveLines() {
        guard live, let resolved = liveResolved, !probingLive else { return }
        let ticket = UUID(),visit = iteration,room = source?.room,pair = failurePair
        probeTicket = ticket
        probingLive = true
        let candidates = resolved.candidates
        Task {
            defer { if probeTicket == ticket { probingLive = false; probeTicket = nil } }
            var results:[String:LiveProbe] = [:]
            await withTaskGroup(of:(String,LiveProbe).self) { group in
                for candidate in candidates where candidate.protocolName.contains("hls") {
                    for url in candidate.urls.prefix(2) {
                        let host = Live.host(url)
                        group.addTask { (host, await LiveProbe.measure(url)) }
                    }
                }
                for await (host,probe) in group {
                    guard probeTicket == ticket,iteration == visit,failurePair == pair,source?.room == room,
                          historyScope == library?.historyScope,library?.privacy.locked == false else {
                        group.cancelAll()
                        return
                    }
                    if probe.reachable,let sample = probe.latencyMS {
                        let previous = UserDefaults.standard.object(forKey:"liveLatency." + host) as? Int ?? 0
                        let next = Live.ewma(previousMs:previous,sampleMs:Int(sample))
                        UserDefaults.standard.set(next,forKey:"liveLatency." + host)
                        results[host] = LiveProbe(reachable:true,latencyMS:Double(next))
                    } else if results[host]?.reachable != true {
                        results[host] = probe
                    }
                }
            }
            guard probeTicket == ticket,iteration == visit,failurePair == pair,source?.room == room else { return }
            liveProbes = results
        }
    }
    func switchToFastestLiveLine() {
        guard let best = Live.fastest(liveLines, active:liveLine, probes:liveProbes) else {
            notice = "没有可用的检测结果"
            return
        }
        switchLiveLine(best.candidate)
    }
    // Switch to another HLS line already present in the resolved candidate list.
    func switchLiveLine(_ index:Int) {
        guard live, let resolved = liveResolved else { return }
        let lines = resolved.candidates.filter { $0.protocolName.contains("hls") && !$0.urls.isEmpty }
        guard index >= 0,index < lines.count,let url = lines[index].urls.first?.secureURL else { return }
        guard let library,library.activeVideo === self,historyScope == library.historyScope,
              !library.privacy.locked,!library.showLogin,!dlna.active,!dlna.busy else { return }
        selectLiveRoute(resolved,index:index,url:0)
        UserDefaults.standard.set(lines[index].key,forKey:"liveLine")
        install(video:url,audio:nil,jump:0,autoplay:requestedPlay)
        notice = "已切换直播线路"
    }
    // The manual/marker banner action.
    func skipSponsorNow() {
        guard let marker = sponsorMarker,sponsorSegments.contains(marker),ready,!busy,!live,
              !scrubbingTimeline,partSelection == nil,
              previewOwner == nil,!storySwitching,!usingProjection,!dlna.active,storyPrompt == nil,
              let library,!library.privacy.locked,historyScope == library.historyScope,
              owner == library.account?.id else { return }
        sponsorCursor.consume(marker,behavior:sponsorPlaybackConfig.behavior(marker))
        seekPastSponsor(marker)
    }
    func jumpToSponsor(_ row:SponsorSegment,for expected:SponsorDraftTarget?) -> Bool {
        guard let expected,expected == draftTarget,sponsorSegments.contains(row),ready,!busy,!live,
              !scrubbingTimeline,partSelection == nil,error == nil,!interruption.active,displacedIntent == nil,
              !dlna.busy,!queuedAudioPause,!sleepDeadlinePassed,UIApplication.shared.applicationState == .active,
              let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
              historyScope == library.historyScope,owner == library.account?.id,sponsorConfig == SponsorBlock.config(),
              previewOwner == nil,!storySwitching,!usingProjection,!dlna.active,storyPrompt == nil,
              let jump = SponsorSegmentInfo(row:row,behavior:sponsorPlaybackConfig.behavior(row)).jump else { return false }
        switch jump {
        case .locate:seek(row.start)
        case .skip:
            guard let action = SponsorSkipTransition(end:row.end,duration:duration,online:!offline,
                    playing:requestedPlay || player.rate > 0),action.recorded(row) != nil else { return false }
            if action.target < clock { sponsorCursor.seek(action.target,rows:sponsorSegments) }
            sponsorCursor.consume(row,behavior:sponsorPlaybackConfig.behavior(row))
            seekPastSponsor(row)
        }
        return true
    }
    @ObservationIgnored private var sponsorCompletion = SponsorSkipTransition.Completion()
    private func seekPastSponsor(_ marker:SponsorSegment,fromPlayback:Bool = false) {
        guard let transition = SponsorSkipTransition(end:marker.end,duration:duration,online:!offline,
                    playing:requestedPlay || player.rate > 0) else { return }
        sponsorMarker = nil
        let automatic = fromPlayback && sponsorPlaybackConfig.behavior(marker) == .automatic
        let lap = fromPlayback && !afterCurrent ? transition.lap(abLoop,position:clock) : nil
        let destination = lap?.rewind ?? transition.target
        if lap == nil {
            sponsorCursor.relocate(destination,afterAutomaticSkipAt:automatic ? ProcessInfo.processInfo.systemUptime : nil)
        }
        let resume = transition.resume && !interruption.active && displacedIntent == nil && !usingProjection &&
            !dlna.active && !dlna.busy && !storySwitching && storyPrompt == nil && error == nil &&
            library?.privacy.locked == false && historyScope == library?.historyScope &&
            (fromPlayback || UIApplication.shared.applicationState == .active)
        movePlayhead(destination,automatic:lap == nil,looping:lap != nil)
        if !offline,!live,!audioOnly,let item = source,let scope = historyScope,
           let recorded = transition.recorded(marker,limit:lap?.limit),
           let library,library.activeVideo === self {
            library.recordSponsorSkip(item,row:recorded,automatic:fromPlayback,scope:scope)
            if recorded.end == transition.target,sponsorConfig.communityTrackingEnabled == true,remoteSegments.contains(marker) {
                let token = iteration,config = sponsorConfig
                Task { @MainActor [weak self,weak library] in
                    guard let self,let library,self.iteration == token,self.source?.key == item.key,
                          library.activeVideo === self,!library.privacy.locked,
                          scope.accepts(library.historyScope,loggedIn:library.account?.id),
                          !self.offline,self.sponsorConfig == config,config == SponsorBlock.config(),
                          self.remoteSegments.contains(marker),
                          let request = SponsorBlockClient.viewRequest(marker,config:config,offline:self.offline,
                              privateMode:UserDefaults.standard.bool(forKey:"privateMode")) else { return }
                    _ = try? await SponsorSegmentLoader.shared.write(request,kind:.viewed)
                }
            }
        }
        if resume,transition.terminal,lap == nil { sponsorCompletion.arm(seekRevision) }
        if resume,!fromPlayback,player.rate == 0 {
            // Do not turn a skip into an explicit replay at the last frame.
            startPlaying(restartAtEnd:false)
        }
        dismissSponsorSkip()
        guard fromPlayback,sponsorConfig.skipUndoBannerEnabled == true,
              let seconds = SponsorUndoPolicy.savedSeconds(marker,target:lap?.limit ?? transition.target) else {
            if sponsorConfig.skipToast != false,UIApplication.shared.applicationState == .active,
               !inPictureInPicture,!requestingPicture,!usingProjection,!dlna.active,!audioOnly,
               let library,library.activeVideo === self,!library.privacy.locked,!library.showLogin,
               historyScope == library.historyScope {
                showFeedback(.message("已跳过 · " + marker.title,"forward.end.fill"))
            }
            return
        }
        lastSponsorSavedSeconds = seconds
        lastSponsorSkip = marker
        sponsorMessage = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            self?.dismissSponsorSkip()
        }
    }
    func seek(_ value:Double) { movePlayhead(value,automatic:false) }
    private func movePlayhead(_ value:Double,automatic:Bool,resumingSource:Bool = false,replay:Bool = false,
                              retainingSound:Bool = false,renewal:PlaybackReissue.Control? = nil,looping:Bool = false,
                              undoing:SponsorSegment? = nil) {
        if let renewal {
            guard renewal == renewalControl else { return }
        } else if stage == "refresh",!ready {
            // Delayed gestures from the old surface cannot drive a dead item.
            return
        }
        cancelPartSelection()
        if automatic || resumingSource || replay { cancelTierRequest() }
        else { cancelPremiumStart() }
        cancelUpgrade(preservingManual:true)
        clearScreenMove()
        if !automatic { previewOwner = nil }
        discardWindowPause()
        cachedAdvance?.cancel(); cachedAdvance = nil
        guard !live, value.isFinite else { return }
        choosingCDN = nil
        if bluetoothResume.waitingForOutput { cancelBluetoothResume() }
        if resumeNotices.origin != nil {
            let origin = resumeOrigin
            resumeNotices.seek(to:value,installing:resumingSource,origin:origin)
        }
        if !resumingSource { failedPart = nil }
        if preheated == nil || duration-value > 25 { cancelPreheat() }
        clearJumpSuggestion()
        deferredLoopEnd = nil
        if let undoing {
            sponsorCursor.jumpBack(undoing,rows:sponsorSegments,config:sponsorPlaybackConfig)
            dismissSponsorSkip()
            _ = sponsorCursor.update(value,rows:sponsorSegments,config:sponsorPlaybackConfig,advancing:false)
        } else if looping {
            // An automatic skip can land beyond B or right at the end.
            // Keep its existing undo timer while invalidating old presses.
            sponsorCursor.loop(to:value,rows:sponsorSegments,config:sponsorPlaybackConfig)
        } else if resumingSource {
            resumeSponsorSource(at:duration > 0 ? min(duration,max(0,value)) : max(0,value))
        } else if !automatic { dismissSponsorSkip(); sponsorCursor.seek(value,rows:sponsorSegments) }
        else { sponsorCursor.endMute() }
        sponsorMarker = nil
        applySponsorMute()
        videoWatch.interrupt(); audioWatch.interrupt()
        mainDeadline.interrupt(); soundDeadline.interrupt()
        resetStallNotice()
        lastCorrection = ProcessInfo.processInfo.systemUptime
        let previousPosition = player.currentTime().seconds
        clock = max(0, duration > 0 ? min(duration, value) : value)
        qualitySwitch.move(to:clock,installing:resumingSource)
        if !resumingSource,!automatic { retryPoint?.move(clock) }
        if !resumingSource,voiceReturn != nil { voiceReturn?.position = clock }
        if storyPresentation.ended,clock < duration { storyPresentation.replay() }
        requestedTime = clock
        if let ms = Int(exactly:(clock*1000).rounded(.down)) { vibration.seek(to:ms) }
        // 3000 represents both the original 1/600 timestamps and exact
        // millisecond cursors supplied by the portrait pager.
        let position = CMTime(seconds:clock,preferredTimescale:3000)
        let ticket = UUID()
        let explicitScrub = bulletScrubbing && !automatic && !resumingSource && !replay
        releaseBulletScrub()
        invalidateBulletTouch()
        suspendWeakPlayback(seek:true)
        seekRevision &+= 1
        if renewal != nil {
            bulletJump = nil
            return
        }
        bulletJump = explicitScrub ? DanmakuExplicitJump(revision:seekRevision,seconds:clock,
            now:ProcessInfo.processInfo.systemUptime,playing:player.timeControlStatus == .playing) : nil
        pendingSeek = ticket
        if let undoing {
            sponsorReturn = .init(seek:ticket,revision:sponsorFeedback.revision,row:undoing)
        }
        // Keep the first-frame cover and displayed target together on a
        // resumed stream. The new AVPlayerItem may still be preparing and
        // reporting its previous time when the seek callback arrives.
        if resumingSource,clock > 0,!offline,!live,!audioOnly,!usingProjection,
           !player.isExternalPlaybackActive,!inPictureInPicture,!requestingPicture,
           !dlna.active,!dlna.busy,ready,player.currentItem != nil,
           UIApplication.shared.applicationState == .active {
            onlineSeek = PlaybackSeekPolicy(ticket:ticket,origin:0,target:clock,playing:requestedPlay,
                now:ProcessInfo.processInfo.systemUptime,resumingSource:true)
        } else if !offline,!automatic,!audioOnly,!usingProjection,!player.isExternalPlaybackActive,
           !inPictureInPicture,ready,firstFrame,!busy,player.currentItem?.status == .readyToPlay,
           previousPosition.isFinite,previousPosition >= 0 {
            onlineSeek = PlaybackSeekPolicy(ticket:ticket,origin:previousPosition,target:clock,
                playing:requestedPlay || player.rate > 0,now:ProcessInfo.processInfo.systemUptime)
        }
        if hasSeparateAudio,(onlineSeek != nil || offline) {
            // Cancel a previously scheduled audio anchor too. Resume only
            // from this seek's current pair, never from its pre-seek rate.
            sound.pause()
        }
        // Chapters, subtitles, BAS buttons, ordinary taps and repeat all
        // need the target window immediately, including when staying paused.
        if replay,activeBulletSource != nil { bulletReplay &+= 1 }
        let alignBullets = explicitScrub || (ready && !resumingSource && error == nil &&
            !usingProjection && !dlna.active && !inPictureInPicture && library?.privacy.locked == false)
        if alignBullets {
            fetchBullets(discontinuity:true,replay:replay)
        } else if let identity = activeBulletSource,bulletWindow.source == identity {
            updateBulletWindow(identity,replay:replay,discontinuity:true)
        }
        player.seek(to:position,toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] finished in
            Task { @MainActor in
                guard let self,self.pendingSeek == ticket else { return }
                if finished,let window = self.onlineSeek,window.ticket == ticket,
                   !window.arrived(self.player.currentTime().seconds) {
                    if let item = self.player.currentItem { self.observeOnlineSeek(item) }
                    return
                }
                self.finishSponsorReturn(ticket,finished:finished)
                self.pendingSeek = nil
                self.samplePosition()
                if explicitScrub && !finished { self.bulletJump = nil }
                // The actual seek may clamp or fail in another segment.
                if alignBullets { self.fetchBullets(discontinuity:true) }
                if finished,self.requestedPlay { self.resumeAlignedSound() }
                // Some AVPlayerItems finish an exact seek without delivering
                // didPlayToEndTime. Both signals share one completion ticket.
                if finished,self.sponsorCompletion.revision == self.seekRevision,
                   self.ready,self.error == nil,!self.interruption.active,self.displacedIntent == nil,
                   let main = self.player.currentItem,main.status == .readyToPlay,
                   self.sponsorCompletion.take(self.seekRevision,actual:main.currentTime().seconds,
                                               duration:self.duration,notification:false) {
                    self.ended()
                }
            }
        }
        if sound.currentItem != nil {
            let aligned = retainingSound && SoundSync.canResume(video:audioTarget(clock),
                audio:sound.currentTime().seconds,offset:syncOffset,rate:rate,seeking:audioSeek != nil)
            if !aligned { syncToPicture() }
        }
        updateNowPlaying()
    }
    private func updateHeartbeat(flush:Bool) {
        guard hasPlayed,!offline,!live,let owner,let source,source.cid > 0,
              let library,let scope = historyScope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,PlaybackHeartbeat.permitted(UserDefaults.standard) else {
            heartbeat = PlaybackHeartbeat()
            return
        }
        let running = !flush && player.timeControlStatus == .playing && pendingSeek == nil
        let now = ProcessInfo.processInfo.systemUptime
        guard running || heartbeat.sessionStart != nil else { return }
        heartbeat.sample(clock,playing:running,now:now)
        // Account for actual viewing immediately. Only defer the first
        // periodic network send, never the final pause or exit report.
        guard flush || postLoad.remaining(.heartbeat,now:now) == 0 else { return }
        guard running || flush,let start = heartbeat.sessionStart,
              duration >= 1,duration < Double(Int.max),clock.isFinite,clock >= 0,clock < Double(Int.max),
              heartbeat.due(position:Int(clock),now:now,flush:flush),
              let fields = heartbeat.report(source,position:clock,duration:duration,start:start,
                                            mid:scope.history,audio:audioOnly) else { return }
        Task {
            guard scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  PlaybackHeartbeat.permitted(UserDefaults.standard) else { return }
            do { try await Service.shared.playbackHeartbeat(fields,scope:scope) }
            catch is CancellationError { return }
            catch {
                if scope.accepts(library.historyScope,loggedIn:library.account?.id) {
                    library.syncFailure = "云端播放心跳未确认"
                }
            }
        }
    }
    private func save(background:Bool = false) {
        guard hasPlayed, let source, !live,clock.isFinite,clock >= 0,clock < Double(Int.max),
              duration.isFinite,duration >= 0,duration < Double(Int.max),
              UserDefaults.standard.object(forKey: "remember") as? Bool != false else { return }
        guard let library,let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id else { return }
        let position = reportingEnd && duration > 0 ? duration : clock
        library.record(source, position:position,duration:duration,scope:historyScope,
                       listenID:audioOnly && !watchLater ? original?.key : nil)
        if !offline,owner != nil,PlaybackHeartbeat.permitted(.standard),
           let row = PlaybackReportPolicy.Snapshot(item:source,scope:historyScope,token:progressVisit,
                position:position,duration:duration,start:startedAt,played:hasPlayed,
                background:background || UIApplication.shared.applicationState == .background,ended:reportingEnd) {
            library.playbackReports.submit(row,library:library)
        }
        lastSaved = Int(position)
    }
    private func ended() {
        // A late AVPlayer notification (or a sponsor seek completion) may
        // arrive after the alarm already paused this item. Never step the
        // listening queue or replay a loop from that same completion.
        guard sleepPausedPlayer != iteration,!expireSleepTimer() else { return }
        clearScreenMove()
        if previewOwner != nil {
            pendingSeek = nil
            clock = duration
            pause()
            return
        }
        // A terminal SponsorBlock jump and an AVPlayer end notification
        // share this path. Check the intended destination before dropping
        // its seek ticket or starting the next episode.
        if handleLoopBoundary(ended:true) { return }
        if onlineSeek != nil { pendingSeek = nil }
        vibration.pause()
        #if DEBUG && targetEnvironment(simulator)
        if inlineProbe { inlineEnded = true }
        #endif
        clock = duration
        sampleControls(finished:true)
        let waiting = source?.interactive == true && !audioOnly && !offline && !portraitPager
        let keepCountdown = storyPrompt != nil && promptPauseVersion == storyPauseVersion
        if waiting || story != nil { storyPresentation.didEnd(visible:storyPrompt?.id) }
        let portraitIntent = portraitPager && tapPlaybackIntent
        let commandBeforeEnd = castReturnIntent
        let runningBeforeEnd = tapPlaybackIntent
        reportingEnd = true
        pause()
        reportingEnd = false
        if let sleepTarget,sleepTarget == SleepTimer.Target(source) {
            cancelPartSelection()
            finishSleepTimer(atEnd:true)
            return
        }
        if var pending = partSelection {
            // A requested part takes priority over automatic next/loop.
            // Do not treat this internal pause as a new user command.
            pending.didEnd(before:commandBeforeEnd,after:castReturnIntent,running:runningBeforeEnd)
            partSelection = pending
            return
        }
        portraitEndIntent = portraitIntent
        if keepCountdown { promptPauseVersion = storyPauseVersion }
        if story != nil { updateStory() }
        if storyPrompt != nil || storySwitching { return }
        // Player info may finish after a short video. Hold completion until
        // we know whether there is a choice, including during a graph retry.
        if waiting && story == nil { return }
        completeAfterStory()
    }
    private func completeAfterStory() {
        guard sleepPausedPlayer != iteration,!expireSleepTimer() else { return }
        if let sleepTarget {
            if sleepTarget == SleepTimer.Target(source) { finishSleepTimer(atEnd:true); return }
            setTimer(0)
        }
        if usingProjection { return }
        guard !live,let library,let source,owner == library.account?.id else { return }
        if audioOnly && !library.listeningOffline {
            // Sleep timer and external projection have already been handled.
            if library.listener === self,canStepListening { library.next(1,ended:true) }
            return
        }
        if offline,!watchLater,!portraitPager {
            guard !interacting,!library.privacy.locked else { return }
            cachedAdvance?.cancel()
            cachedAdvance = Task { [weak self,weak library] in
                guard let self,let library,
                      let rows = try? await self.playableParts(source,library:library),
                      !Task.isCancelled,!rows.isEmpty,self.ready,!self.busy,!self.interacting,
                      !self.requestedPlay,!self.playing,self.pendingSeek == nil,!self.usingProjection,
                      self.error == nil,!self.interruption.active,self.displacedIntent == nil,
                      (self.audioOnly ? library.listener === self && library.activeVideo == nil && library.listeningOffline
                                      : library.activeVideo === self) else { return }
                self.cachedAdvance = nil
                self.installParts(rows,current:source,library:library)
                self.continuePlayback(source,library:library)
            }
            return
        }
        continuePlayback(source,library:library)
    }
    private func continuePlayback(_ source:Media,library:Library) {
        let prefs = UserDefaults.standard
        let mode = playbackCompletion
        if portraitPager {
            if !interacting,historyScope == library.historyScope,library.activeVideo === self {
                let event = UUID()
                portraitEnd = event
                portraitDidEnd.send(event)
            }
            return
        }
        let entries = playlist.isEmpty && !offline && !watchLater && source.interactive != true
            ? episodeGuide.continuation(source) : playlist
        let current = EpisodeGuide.playbackIndex(of:source,in:entries,external:!playlist.isEmpty)
        let advance = CompletionChoice.autoList(external:source.episode == 0 && (!playlist.isEmpty || watchLater),
            parts:prefs.bool(forKey:"continueParts"),list:prefs.bool(forKey:"continueList"))
        let next = nearbyStep() ?? mode.next(current:source.cid,parts:watchLater ? [] : playbackParts.map(\.id),index:current,count:entries.count,
                             autoParts:prefs.bool(forKey:"continueParts"),autoList:advance,
                             interacting:interacting)
        if let candidate = nextSuggestion,
           upcoming.queued(after:source,mode:mode) != nil || next == .stop {
            start(candidate,library:library,jump:0,part:candidate.cid > 0 ? candidate.cid : nil,continuing:true,forcedPlay:true)
            return
        }
        switch next {
        case .stop: return
        case .repeatCurrent: replayCurrentItem()
        case .part(let cid):
            if audioOnly {
                guard library.listeningOffline,let next = library.queue.first(where:{ $0.cid == cid && $0.bv == source.bv }) else { return }
                library.listen(next,jump:0)
            } else {
                let input = original ?? source
                if !offline,preparePart(input,library:library,cid:cid,jump:0,forced:true,
                                        online:onlineRequested,afterEnd:true) { return }
                start(input,library:library,jump:0,part:cid,continuing:true,cacheOnly:offline)
            }
        case .entry(let index):
            guard entries.indices.contains(index),playlist.isEmpty || !library.privacy.locked else { return }
            let nextItem = entries[index]
            start(nextItem,library:library,jump:0,part:nextItem.cid > 0 ? nextItem.cid : nil,continuing:true)
        }
    }
    func stopAfterLeavingDetail() {
        // Called only after the detail seat has been relinquished. Exclude
        // every output which can survive disappearance of the detail page.
        guard let library,seat.detail == nil,seat.floating == nil,portraitLoan == nil,!portraitPager,
              !audioOnly,!live,!offline,!usingProjection,!inPictureInPicture,!requestingPicture,
              !player.isExternalPlaybackActive,library.pictureOwner?.delegate.engine !== self,
              library.mini?.engine !== self,library.listener !== self,!library.privacy.locked,
              UIApplication.shared.applicationState == .active,
              !UserDefaults.standard.bool(forKey:"privateMode"),player.currentItem != nil
        else { stop(); return }
        stop(retiringWith:library.playbackRelease)
    }
    func stop() { stop(retiringWith:nil) }
    private func stop(retiringWith release:PlaybackRelease?) {
        discardNearbyOrder()
        if audioOnly,let library,library.listener === self {
            if library.audioBarSession?.id == iteration { library.clearAudioBar() }
            library.resetListenOrder()
        }
        if portraitLoan != nil { portraitLoan = nil; portraitPager = false }
        portraitCommandVisit = nil
        portraitCommandRoute = nil
        stopPortraitWindow()
        missingMedia = MissingMediaFiles()
        backgroundChoices.clear()
        reversedCollections = []
        partOrder = VideoPartOrderPolicy()
        if library?.activeVideo === self { library?.activeVideo = nil }
        // A listening queue or another player can retire this transport
        // between AVKit's successful restore reply and didStop. Remove only
        // the cover created for this transport, never stop the new owner.
        if let library,let restored = library.resumedVideo,
           PictureReturn.ownsRestoredDetail(samePlayer:restored.session.engine === self,
               seat:seat.detail,detail:restored.id,claim:restored.pictureClaim) {
            _ = seat.leave(restored.id,to:nil)
            library.resumedVideo = nil
        }
        if let current = library?.mini,current.engine === self {
            _ = seat.take(current.id,detail:nil)
            library?.mini = nil
        }
        resetPlayback(retiringWith:release)
        #if DEBUG && targetEnvironment(simulator)
        if miniProof == "again",library?.mini == nil,library?.activeVideo == nil,
           player.currentItem == nil,sound.currentItem == nil,player.rate == 0,sound.rate == 0,
           routeToken == nil,inactiveToken == nil,resumptionToken == nil,finishToken == nil,
           failureTokens.isEmpty,comments == nil,runner == nil,monitor == nil {
            recordMini("closed")
        }
        proofVideo = nil
        proofAudio = nil
        #endif
    }
    private func resetPlayback(keepingPicture:Bool = false,keepingReceiver:Bool = false,
                               retiringWith release:PlaybackRelease? = nil) {
        editedSource = nil
        clearScreenMove()
        sponsorCompletion = SponsorSkipTransition.Completion()
        discardWindowPause()
        playbackIssues.clear()
        portraitPause = nil
        // A new committed page uses the ordinary firstFrame gate. Its loan
        // survives start(), and is retired only by reclaim, discard or stop.
        awaitingPortraitOutput = false
        clearPlayerExtensions()
        clearCastUpdate(keep:keepingReceiver)
        removeStereoTap()
        outputRevision = UUID()
        gainRequest = nil
        setVideoMode(.preset)
        pendingPremium = nil
        pendingManualQuality = nil
        chosenMirrors = nil
        stopWeakPlayback()
        stopStallProbe()
        cachedAdvance?.cancel(); cachedAdvance = nil
        cancelPreheat()
        clearSleepPrompt()
        vibration.clear()
        vibrationFallback = nil
        fullscreenTools?.cancelEpisode()
        fullscreenTools?.clearNativeSession()
        portraitEnd = nil
        projectionRemote = ProjectionRemote()
        releaseRemote()
        invalidateFoldPause()
        if !keepingPicture { endPictureOwnership() }
        pictureFailure = nil
        controlsLocked = false
        iteration = UUID()
        postLoad = PlaybackPostLoad()
        postDisabledFor = nil
        bulletRestriction = nil
        clearJumpSuggestion()
        recommendations = []
        heatOperation = UUID()
        heatCache = nil
        heatDensitySource = nil
        heat = nil; highlights = []
        cancelSpeedGuide()
        if let saved = heldRate.release(force:true) { rate = saved; player.defaultRate = saved }
        if let routeToken { NotificationCenter.default.removeObserver(routeToken) }
        bluetoothHistory = BluetoothPlaybackResume.RouteHistory()
        routeToken = nil
        if let inactiveToken { NotificationCenter.default.removeObserver(inactiveToken) }
        if let resumptionToken { NotificationCenter.default.removeObserver(resumptionToken) }
        inactiveToken = nil
        resumptionToken = nil
        interruption = PlaybackInterruption()
        cancelAudioHandoff()
        runner?.cancel()
        runner = nil
        clearFailureObservers()
        tierWork?.cancel(); tierWork = nil
        refreshWork?.cancel(); refreshWork = nil
        mp4Work?.cancel(); mp4Work = nil
        compatible = false; checkingMP4 = false; priorStreams = nil; priorQuality = 0
        recovery = SourceRecovery(); recoveryHint = nil
        timeoutRecovery.reset(); qualitySwitch.reset(); audioSwitch.reset()
        offlineRetry = false
        seekDeadline = LocalSeekDeadline()
        audioSeekDeadline = LocalSeekDeadline()
        abLoop = AbLoop()
        pendingPartReload = nil
        retryPoint = nil
        audioRecovery = AudioRecovery(); audioSeek = nil
        projectionQuality = nil
        codecs = VideoCodecSession(); codecHint = nil
        previousCodecs = nil; pendingCodec = nil
        videoDetailSnapshot = nil
        currentVideo = nil; currentAudio = nil; languages = []
        manualSound = nil
        routeAudio = PlayerRouteAudioPolicy.Session()
        supportsDeviceEffect = false
        deviceEffect = nil
        calibrationKey = nil
        audioRequest = Pai.autoAudio; audioHint = nil; backupVariants = []; awaitingSound = false
        branchWork?.cancel(); branchWork = nil
        story = nil; storyPrompt = nil; storyPresentation = StoryPresentation()
        storyDeadline = nil; storySeconds = nil; storySwitching = false
        resumeAfterQuestion = false; storyIssue = nil; choiceFailure = nil
        resetBullets()
        monitor?.cancel()
        monitor = nil
        if let finishToken { NotificationCenter.default.removeObserver(finishToken) }
        finishToken = nil
        pause()
        for old in [player,sound] {
            old.currentItem?.cancelPendingSeeks()
            old.cancelPendingPrerolls()
            // Retain the paused image until install replaces it directly.
            if release == nil && (!keepingPicture || old !== player) { old.replaceCurrentItem(with:nil) }
        }
        if let release {
            let retired = [player,sound]
            if display?.player === player { display?.player = nil }
            for old in retired { old.isMuted = true }
            player = AVPlayer()
            sound = AVPlayer()
            player.defaultRate = rate
            adjustVolume(0)
            release.take(retired)
        }
        consumedCuts = []
        localCopy = nil
        onlineRequested = false
        projectionExport?.discard(); projectionExport = nil
        videoHosts = []; audioHosts = []; requestedTime = 0; pendingSeek = nil
        waitingForSwitchFrame = false
        firstFrame = false
        entryPoster = nil
        bulletPlacement = nil
        #if DEBUG && targetEnvironment(simulator)
        surfaceSeekState = ""
        #endif
        resetZoom()
        historyScope = nil
        preparedInfo = nil
        maskMetadata = nil
        discardMaskReader()
        dragPreview = nil
        showFeedback(nil)
        obsoleteQueuePart = nil
        failedPart = nil
        returningRetry = nil
        interruptedReturn = nil
        resumeNotices = PlaybackResumeNoticePolicy()
        hasHDPlaybackAccess = false
        source = nil; original = nil; streams = nil; resumeSuggestion = nil
        liveResolved = nil; liveQualities = []; liveQuality = 0; liveLine = 0; liveURLIndex = 0
        liveProbes = [:]; probingLive = false
        dismissSponsorSkip()
        resetSponsorInference()
        sponsorWork?.cancel(); sponsorWork = nil; sponsorSegments = []; sponsorTracks = []; sponsorMarker = nil
        sponsorFetchPending = false
        remoteSegments = []; sponsorMemory = SponsorDraftMemory(); sponsorCursor = SponsorCursor()
        whitelistedSponsorConfig = nil
        sponsorFeedback = SponsorFeedbackSession()
        applySponsorMute()
        parts = []; chapters = []; episodeGuide = EpisodeGuide(); subtitles.reset(storingIn:library)
        clock = 0; duration = 0; quality = 0; lastSaved = 0
        awaitingPartOutput = false
        ready = false; busy = false; buffering = false; hasPlayed = false; offline = false
        setTimer(0)
    }
    var information:PlaybackInformation {
        func number(_ value:Double) -> String { value.isFinite && value >= 0 ? String(format:"%.2f 秒",value) : "未知" }
        func bitrate(_ value:Int?) -> String? {
            guard let value,value > 0 else { return nil }
            return "\(value/1000) kbps"
        }
        let main = player.currentItem
        let audio = sound.currentItem
        let size = main?.presentationSize ?? .zero
        let stageName = ["start":"准备","view":"视频详情","playurl":"获取线路","refresh":"更新线路","media":"媒体加载","offline":"本机文件"][stage] ?? "播放器"
        let state = error != nil ? "失败" : busy || main?.status == .unknown ? "加载中" : buffering ? "缓冲中" : playing ? "播放中" : ready ? "已暂停" : "等待"
        let route = usingProjection ? "AirPlay 单文件" : compatible ? "兼容 MP4" : live ? "直播" : offline ? "本机缓存" : audio != nil ? "DASH 双轨" : main != nil ? "单文件" : "未就绪"
        var data = PlaybackInformation()
        data.add("状态",state)
        data.add("阶段",stageName)
        data.add("错误码",errorCode == 0 ? nil : String(errorCode))
        data.add("线路",usesEditedSource ? (audio == nil ? "临时线路 · 单文件" : "临时线路 · 双轨") :
            (missingVideoSound ? "DASH · 未选择音轨" : route))
        data.add("当前 CDN",cdnOptions.first(where:{ $0.current })?.title)
        if display != nil && !live && !audioOnly { data.add("首帧",firstFrame ? "已显示" : "等待画面") }
        if let soundSource = audio ?? main {
            let active = soundSource.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
            data.add("音轨检测",active ? (audio == nil ? "主文件内嵌" : "已选中独立音轨") : "未确认")
        }
        if !usesEditedSource {
            if let audioHint { data.add("音质提示",audioHint) }
            data.add("画质",Pai.quality[projectionQuality ?? quality])
        }
        if size.width > 0 && size.height > 0 && size.width < 100000 && size.height < 100000 {
            data.add("画面尺寸","\(Int(size.width)) × \(Int(size.height))")
        }
        if !usesEditedSource && !usingProjection && !compatible {
            data.add("视频编码",codecName)
            data.add("编码切换记录",codecHint)
            data.add("视频标称码率",bitrate(currentVideo?.bandwidth))
            data.add("音质",audioName)
            data.add("音频标称码率",bitrate(currentAudio?.track.bandwidth))
        }
        data.add("当前输出",routeLabel)
        data.add("应用音量",player.isMuted ? "静音" : "\(Int(player.volume*100))%")
        data.add("倍速",String(format:"%g×",rate))
        if let main {
            data.add("主播放进度",number(main.currentTime().seconds))
            data.add("前方缓冲",number(Self.forward(main)))
            if let audio {
                data.add("音轨进度",number(audio.currentTime().seconds))
                data.add("音轨缓冲",number(Self.forward(audio)))
                if let ms = SoundCalibration.delta(video:main.currentTime().seconds,audio:audio.currentTime().seconds) {
                    data.add("音轨减画面","\(ms) ms")
                }
                data.add("同步校准",SoundCalibration.label(syncOffset))
            }
        }
        return data
    }

    struct PortraitCommand:Equatable {
        let session:UUID
        let visit:UUID
        let source:String
        let slot:String
        let row:Media
        let next:Bool
        let pause:UInt
    }
    let portraitCommand = PassthroughSubject<PortraitCommand,Never>()
    @ObservationIgnored private(set) var portraitRemotePause:UInt = 0
    var portraitPlaybackID:UUID? { portraitPager ? iteration : nil }
    @ObservationIgnored private weak var portraitCommandVisit:PortraitMainPlayerSyncPolicy.Visit?
    @ObservationIgnored private var portraitCommandRoute:PortraitRemoteRoute?
    func bindPortraitCommands(_ visit:PortraitMainPlayerSyncPolicy.Visit,route:PortraitRemoteRoute) {
        guard portraitPager,ownsVideoEnhancement,!visit.finished,visit.scope == historyScope,
              visit.shared ? portraitLoan?.id == visit.id : portraitLoan == nil else { return }
        portraitCommandVisit = visit
        portraitCommandRoute = route
        updateNowPlaying()
    }
    func unbindPortraitCommands(_ visit:PortraitMainPlayerSyncPolicy.Visit) {
        guard portraitCommandVisit === visit else { return }
        portraitCommandVisit = nil
        portraitCommandRoute = nil
        updateNowPlaying()
    }
    private func portraitStep(next:Bool) -> PortraitCommand? {
        guard portraitPager,controlsThisSession,ownsVideoEnhancement,ready,!busy,!offline,
              !interacting,!controlsLocked,!inPictureInPicture,!requestingPicture,!inFullScreen,
              !dlna.active,!dlna.busy,!usingProjection,!externalVideo,!player.isExternalPlaybackActive,
              !interruption.active,!bluetoothResume.pending,!storySwitching,storyPrompt == nil,
              pendingSeek == nil,error == nil,let source,let library,!library.showLogin,
              library.sleepFinished == nil,library.mini == nil,library.pictureOwner == nil,
              let visit = portraitCommandVisit,!visit.finished,
              visit.accepts(library.historyScope,user:library.account?.id,seat:visit.seat),
              visit.shared ? portraitLoan?.id == visit.id : portraitLoan == nil,
              let route = portraitCommandRoute,route.matches(source) else { return nil }
        let series = visit.external == nil
            ? PortraitSeries(source:source,guide:episodeGuide,inherited:route.inherited) : nil
        let reverse = series.map { library.descending($0.season.collectionID) } ?? false
        guard let target = route.target(source,list:visit.external,series:series,next:next,
                                        loop:CompletionChoice.current() == .loop,reverse:reverse) else { return nil }
        let background = UIApplication.shared.applicationState == .background
        if background || !route.foreground {
            guard route.permits(systemBackground:background,currentAudio:sessionExit(.read()).background,
                                destinationAudio:permitsPortraitBackgroundTarget(target)) else { return nil }
        }
        return .init(session:iteration,visit:visit.id,source:source.key,slot:route.slot.key,
                     row:target,next:next,pause:portraitRemotePause)
    }
    func acceptsPortraitCommand(_ command:PortraitCommand) -> Bool {
        guard command == portraitStep(next:command.next) else { return false }
        return !expireSleepTimer()
    }

    private enum TrackDestination {
        case portrait(PortraitCommand)
        case listen
        case part(Int)
        case video(Media,back:Bool)
    }

    // PlayerKeyboardPolicy and VideoPlayerSectionHosts. Bracket keys
    // navigate only the current BV's own parts, independently of headset mode.
    private var ownsKeyInput:Bool {
        guard let library,library.activeVideo === self,owner == library.account?.id,
              historyScope == library.historyScope,!library.privacy.locked,displacedIntent == nil,
              ready,!busy,!audioOnly,!live,!storySwitching,storyPrompt == nil,!usingProjection,
              !inPictureInPicture,!interruption.active,error == nil else { return false }
        return true
    }

    var padVisit:UUID? {
        guard ownsKeyInput,!portraitPager,!requestingPicture,!dlna.busy,library?.showLogin == false,
              !player.isExternalPlaybackActive,!sleepDeadlinePassed,
              !scrubbingTimeline,previewOwner == nil,partSelection == nil else { return nil }
        return iteration
    }
    private(set) var padShade:Double = 0
    func adjustPadShade(_ delta:Double) {
        guard padVisit != nil,inFullScreen,!controlsLocked,delta.isFinite else { return }
        let value = min(1,max(PlayerGestureLevel.Kind.brightness.minimum,1-padShade+delta))
        padShade = 1-value
        showFeedback(.brightness(PlayerFeedback.percentage(value),raw:value),seconds:0.85)
    }
    func beginPadSpeed(_ value:Float) -> UUID? {
        guard padVisit != nil,!dlna.active,!controlsLocked,!heldRate.locked,heldRate.previous == nil,
              PlayerPadConfig.rates.contains(Double(value)) else { return nil }
        pressSpeed(value)
        guard let token = heldRate.token else { return nil }
        showFeedback(.speed(value,temporary:true,lockable:false),seconds:nil)
        return token
    }
    func endPadSpeed(_ token:UUID) {
        guard heldRate.owns(token),!heldRate.locked else { return }
        releaseSpeed()
    }

    @discardableResult func applyPlayerKey(_ action:PlayerKeyAction) -> PlayerShortcut? {
        guard ownsKeyInput else { return nil }
        guard !controlsLocked || action == .slot(.lock) else { return nil }
        switch action {
        case .step,.digit:
            if let time = action.destination(clock:surfaceClock,duration:surfaceDuration) {
                surfaceSeek(time,session:dlna.sessionID)
                controlsPulse &+= 1
            }
        case .volume(let sign):
            if sign > 0 && userMuted { setUserMute(false) }
            adjustVolume(Float(sign)*0.05)
            showFeedback(.volume(PlayerFeedback.percentage(Double(volume)),muted:userMuted))
        case .rate(let multiple):
            speed(Float(multiple))
        case .exit: break
        case .slot(let slot):
            switch slot {
            case .play:
                if dlna.active { surfaceToggle(session:dlna.sessionID) }
                else if incomingPartWantsPlay || requestedPlay || playing || buffering { pause() } else { play() }
                controlsPulse &+= 1
            case .mute:
                setUserMute(!userMuted)
                showFeedback(.volume(PlayerFeedback.percentage(Double(volume)),muted:userMuted))
            case .lock: lockControls(!controlsLocked)
            case .previous,.next:
                let forward = slot == .next
                guard let source,source.interactive != true,
                      let index = PlayerRemoteSession.adjacent(current:parts.firstIndex(where:{ $0.id == source.cid }),
                                                               count:parts.count,next:forward != reversedParts,wrap:false),
                      let row = episodeGuide.groups.flatMap(\.rows).first(where:{
                          $0.part && $0.item.bv == source.bv && $0.item.cid == parts[index].id
                      }) else {
                    showFeedback(.message(forward ? "已经是最后一分 P" : "已经是第一分 P",forward ? "forward.end" : "backward.end"))
                    return nil
                }
                selectEpisode(row)
            default: return slot
            }
        }
        return nil
    }

    func currentFrame() async throws -> UIImage {
        guard ownsKeyInput,!controlsLocked,firstFrame,let item = player.currentItem else {
            throw Failure("画面尚未就绪")
        }
        let token = iteration
        let instant = item.currentTime()
        let asset = item.asset
        do {
            guard instant.isNumeric,try await asset.load(.hasProtectedContent) == false else {
                throw Failure("当前视频无法截取画面")
            }
            try Task.checkCancellation()
            guard iteration == token,player.currentItem === item,ownsKeyInput else { throw CancellationError() }
            let generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width:3840,height:3840)
            let tolerance = CMTime(value:1,timescale:15)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let frame = try await generator.image(at:instant)
            try Task.checkCancellation()
            guard iteration == token,player.currentItem === item,ownsKeyInput,!controlsLocked else { throw CancellationError() }
            return UIImage(cgImage:frame.image)
        } catch {
            guard !Task.isCancelled,iteration == token,player.currentItem === item,ownsKeyInput,
                  !controlsLocked else { throw CancellationError() }
            throw error
        }
    }

    // DLNA keeps a separate binding and controller. Local route or sleep
    // callbacks must not discard commands for the television.
    private func discardPendingRemote(preservingPause:Bool = false) {
        guard televisionRemoteID == nil else { return }
        let cutoff = ContinuousClock().now
        if preservingPause,controlsThisSession,let remoteSession {
            let active = requestedPlay || playing || buffering || player.rate > 0 || sound.rate > 0 ||
                audioHandoff != nil || portraitPause != nil || windowPause.pending
            remoteInbox?.preservePause(in:remoteSession,active:active,through:cutoff)
        }
        remoteSession?.discardPending(preservingPause:preservingPause,at:cutoff)
    }

    private var controlsThisSession:Bool {
        guard let library,library.remoteOwner === self,remoteSession?.id == iteration,
              owner == library.account?.id,historyScope == library.historyScope,
              source != nil,displacedIntent == nil else { return false }
        if audioOnly { return library.listener === self && library.activeVideo == nil }
        return library.activeVideo === self
    }

    private var mediaButtonMode:MediaButtonMode { MediaButtonMode.current() }

    private func remoteDestination(_ target:TrackDestination?) -> PlayerRemoteSession.Destination? {
        guard let source,let target else { return nil }
        switch target {
        case .part(let cid):return .part(bv:source.bv,cid:cid)
        case .video(let item,let back):
            return .video(key:item.key,aid:item.aid,episode:item.episode,back:back)
        case .portrait(let command):
            return .portrait(visit:command.visit,slot:command.slot,key:command.row.key,
                             aid:command.row.aid,pause:command.pause)
        case .listen:
            guard let library else { return nil }
            return .listen(visit:library.listenVisit,order:library.listenOrder,
                           source:source.key,parts:parts.map(\.id))
        }
    }

    private func remoteQueuePosition(_ library:Library) -> PlayerRemoteSession.QueuePosition? {
        guard !live,!portraitPager,!externalVideo,!usingProjection,let source,
              source.episode == 0,source.interactive != true else { return nil }
        if audioOnly {
            let visit = library.listenVisit
            guard visit.current == original?.key,original?.bv == source.bv,
                  visit.scope == historyScope else { return nil }
            return .init(visit.selected,count:visit.keys.count)
        }
        guard nearbyVideoOrder == nil else { return nil }
        if !playlist.isEmpty { return .init(source:source,entries:playlist) }
        guard !watchLater,source.cid > 0 else { return nil }
        return .init(parts.firstIndex { $0.id == source.cid },count:parts.count,reversed:reversedParts)
    }

    private var acceptsRemoteSeek:Bool {
        ready && !busy && !live && duration.isFinite && duration > 0 && !storySwitching &&
            storyPrompt == nil && permitsSystemRemote && !interruption.active && error == nil &&
            (!externalVideo || projectionRemote.window != nil)
    }

    private func adjacentTrack(next:Bool,fromMenu:Bool = false) -> TrackDestination? {
        if fromMenu {
            guard ownsKeyInput,!portraitPager,!inFullScreen,!controlsLocked,!requestingPicture,
                  !dlna.active,!dlna.busy,!player.isExternalPlaybackActive,library?.showLogin == false,
                  partSelection == nil,trackChangeContext else { return nil }
        }
        if portraitPager { return portraitStep(next:next).map { .portrait($0) } }
        guard let library,let source,fromMenu || controlsThisSession,!library.privacy.locked,
              ready,!busy,!storySwitching,storyPrompt == nil,source.interactive != true,
              !usingProjection,!externalVideo,!interruption.active,error == nil else { return nil }
        if audioOnly {
            return library.canStepListen(next ? 1 : -1) ? .listen : nil
        }
        if let step = nearbyStep(next:next,automatic:false) {
            switch step {
            case .part(let cid):return .part(cid)
            case .entry(let i):return playlist.indices.contains(i) ? .video(playlist[i],back:!next) : nil
            case .stop,.repeatCurrent:return nil
            }
        }
        // A part precedes the playlist. Explicit remote actions can step even
        // with auto-advance disabled, but never play an unsolicited suggestion.
        if !watchLater,let i = PlayerRemoteSession.adjacent(current:parts.firstIndex { $0.id == source.cid },
                                                          count:parts.count,next:next != reversedParts,wrap:false) {
            let cid = parts[i].id
            if cid > 0,cid != source.cid,
               !offline || library.stored.contains(where:{ $0.item.bv == source.bv && $0.item.cid == cid }) {
                return .part(cid)
            }
        }
        let entries = playlist.isEmpty && !watchLater && !offline ? episodeGuide.continuation(source,reversed:reversedSeason) : playlist
        let looping = CompletionChoice(rawValue:UserDefaults.standard.integer(forKey:"completionChoice")) == .loop
        let index = EpisodeGuide.playbackIndex(of:source,in:entries,external:!playlist.isEmpty)
        if let i = PlayerRemoteSession.adjacent(current:index,count:entries.count,next:next,wrap:looping),
           entries[i].key != source.key,
           !offline || library.stored.contains(where:{ $0.id == entries[i].key }) {
            return .video(entries[i],back:false)
        }
        guard canShowDrawer else { return nil }
        let item = next ? upcoming.queued(after:source,mode:looping ? .loop : .ordered) : upcoming.previous
        guard let item,VideoUpNext.valid(item,current:source) else { return nil }
        return .video(item,back:!next)
    }

    // PortraitMoreMenuEntry.PREVIOUS_EPISODE / NEXT_EPISODE always change
    // items. A headset configured for skips must not turn this into a seek.
    func menuEpisode(next:Bool) -> PlayerRemoteSession.Destination? {
        remoteDestination(adjacentTrack(next:next,fromMenu:true))
    }
    func stepMenuEpisode(next:Bool,expected:PlayerRemoteSession.Destination) {
        guard UIApplication.shared.applicationState == .active,
              let target = adjacentTrack(next:next,fromMenu:true),
              remoteDestination(target) == expected else { return }
        _ = stepDestination(target,next:next)
    }
    private func navigateRemote(next:Bool) -> Bool {
        let target = adjacentTrack(next:next)
        switch mediaButtonMode.step(next:next,hasTrack:target != nil,live:live) {
        case .skip(let seconds):
            return applyRemoteSeek(.skip(Double(seconds)))
        case .unavailable: return false
        case .track:
            guard let target else { return false }
            return stepDestination(target,next:next)
        }
    }
    private func stepDestination(_ target:TrackDestination,next:Bool) -> Bool {
        guard let library,let source else { return false }
        nearbyBackward = !next && nearbyVideoOrder != nil
        defer { nearbyBackward = false }
        switch target {
        case .portrait(let command):
            // Only StoryFeed can resolve aliases, update the return visit
            // and install the playing slot. Never move the detail queue here.
            portraitCommand.send(command)
            return true
        case .listen: return library.next(next ? 1 : -1)
        case .part(let cid):
            start(original ?? source,library:library,jump:0,part:cid,continuing:true,forcedPlay:true,
                  online:!offline && onlineRequested,cacheOnly:offline,selectedEpisode:true)
        case .video(let media,let back):
            start(media,library:library,jump:0,part:media.cid > 0 ? media.cid : nil,continuing:true,forcedPlay:true,cacheOnly:offline)
            if back { previousQueueKey = media.key }
        }
        return true
    }

    private func applyRemoteSeek(_ event:PlayerRemoteCommand) -> Bool {
        guard acceptsRemoteSeek else { return false }
        let sample = externalVideo ? nil : player.currentItem?.currentTime().seconds
        guard let target = event.target(clock:clock,duration:duration,live:live,
                                        actual:sample,pending:pendingSeek != nil) else { return false }
        if externalVideo {
            guard projectionControlID != nil,let point = projectionRemote.destination(target),
                  externalWindow()?.contains(point) == true else { return false }
            if case .seek = event,point != target { return false }
            seek(point)
        } else { seek(target) }
        return true
    }

    @discardableResult private func handleRemote(_ event:PlayerRemoteCommand,token:UUID,time:Double,
                                                 arrived:ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard controlsThisSession,let library,!library.privacy.locked,permitsSystemRemote,
              token == iteration,televisionRemoteID == nil,!dlna.active,!dlna.busy else { return false }
        if event == .next || event == .previous,mediaButtonMode != .seek {
            let next = event == .next
            // A playlist edit may occur before the next Now Playing tick.
            // Reject the stale target before consuming the system timestamp.
            guard remoteSession?.matches(next:next,target:remoteDestination(adjacentTrack(next:next))) == true else {
                updateNowPlaying()
                return false
            }
        }
        guard remoteSession?.receive(session:token,time:time,active:true,command:event,arrived:arrived) == true else { return false }
        // A headset command can reach the actor before a sleeping alarm.
        // Do this before resolving Next, which may otherwise force autoplay.
        if expireSleepTimer() { return event == .pause }
        guard event.allowed(interrupted:interruption.active,awaitingRoute:audioHandoff != nil) else { return false }
        let status = player.timeControlStatus
        let moving = playing || player.rate > 0 || sound.rate > 0 || status == .playing
        let waiting = buffering || status == .waitingToPlayAtSpecifiedRate
        switch event {
        case .play,.pause,.toggle:
            let shouldPause = event == .pause || (event == .toggle &&
                (incomingPartWantsPlay || requestedPlay || moving || waiting || audioHandoff != nil || portraitPause != nil))
            if shouldPause {
                // A system Pause can arrive when both tracks are already at
                // rest because we suspended them. It still revokes resume.
                if portraitPager {
                    portraitPause = nil
                    portraitRemotePause &+= 1
                    if !interruption.active,audioHandoff == nil,!bluetoothResume.pending,!requestedPlay,!moving,!waiting { return true }
                }
                if manualAudio != nil || audioHandoff != nil || bluetoothResume.pending { pause(); return true }
                if windowPause.pending { discardWindowPause(); return true }
                guard interruption.active || incomingPartWantsPlay || !PlaybackRemoteIntent.pauseIsNoop(requested:requestedPlay,
                    playing:moving,buffering:waiting) else { return false }
                pause()
            } else {
                guard !interruption.active,!storySwitching,storyPrompt == nil,error == nil,ready || busy,
                      !requestedPlay || (!busy && !PlaybackRemoteIntent.playIsNoop(requested:requestedPlay,
                        playing:moving,buffering:waiting,interruption:false)) else { return false }
                play()
            }
            return true
        case .next,.previous: return navigateRemote(next:event == .next)
        case .seek,.skip: return applyRemoteSeek(event)
        }
    }

    // AirPlay still uses the local AVPlayer's route. DLNA has a separate
    // transport and must never fall through into a local command handler.
    private var televisionAllowed:Bool {
        controlsThisSession && library?.privacy.locked == false && permitsSystemRemote &&
            !externalVideo && !usingProjection && !audioOnly && dlna.active && !dlna.contact.suspended
    }

    // Called when an in-app or receiver command completes, when polling
    // publishes state and on the playback clock. No new audio session or
    // background entitlement is requested for a suspended application.
    func refreshTelevisionRemote() {
        // Includes the isPlaying observation and polls after an uncertain Play reply.
        reconcileReceiverHandoff()
        guard controlsThisSession else {
            if televisionRemoteID != nil { releaseRemote() }
            return
        }
        guard dlna.active || televisionRemoteID != nil || televisionTransition != dlna.busy else { return }
        updateNowPlaying()
    }

    private func publishTelevision(_ id:UUID,remote:MPRemoteCommandCenter,center:MPNowPlayingInfoCenter) {
        let allowed = televisionAllowed && dlna.sessionID == id
        let commandsEnabled = allowed && !dlna.busy && televisionCommand == nil
        func enable(_ command:MPRemoteCommand,_ value:Bool) {
            if command.isEnabled != value { command.isEnabled = value }
        }
        enable(remote.playCommand,commandsEnabled && !dlna.isPlaying && !interruption.active)
        enable(remote.pauseCommand,commandsEnabled && (dlna.isPlaying || dlna.isBuffering))
        enable(remote.togglePlayPauseCommand,commandsEnabled && (dlna.isPlaying || !interruption.active))
        enable(remote.stopCommand,commandsEnabled)
        enable(remote.nextTrackCommand,false)
        enable(remote.previousTrackCommand,false)
        enable(remote.changePlaybackPositionCommand,false)
        enable(remote.skipForwardCommand,false)
        enable(remote.skipBackwardCommand,false)
        guard allowed,let library,let device = dlna.device else {
            televisionPublication = PlayerTelevisionRemotePolicy()
            center.nowPlayingInfo = nil
            return
        }
        let hidden = library.privacy.enabled || UserDefaults.standard.bool(forKey:"privateMode")
        let snapshot = PlayerTelevisionRemotePolicy.State(id:id,title:dlna.title,device:device.name,
            playing:dlna.isPlaying,buffering:dlna.isBuffering,position:dlna.position,
            duration:dlna.duration,hidden:hidden)
        guard televisionPublication.publish(snapshot,at:remoteUpdateTime) else { return }
        var info:[String:Any] = [
            MPMediaItemPropertyTitle:snapshot.title,
            MPNowPlayingInfoPropertyIsLiveStream:false,
            MPNowPlayingInfoPropertyMediaType:MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate:snapshot.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate:Float(1)
        ]
        if let detail = snapshot.detail { info[MPMediaItemPropertyArtist] = detail }
        if snapshot.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = snapshot.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = snapshot.position
        }
        center.nowPlayingInfo = info
    }

    private func configureTelevision(_ remote:MPRemoteCommandCenter,id:UUID,token:UUID) {
        let binding = remoteBinding
        let revision = projectionRemote.revision
        let bindings:[(MPRemoteCommand,PlayerTelevisionRemotePolicy.Action)] = [
            (remote.playCommand,.play),(remote.pauseCommand,.pause),
            (remote.togglePlayPauseCommand,.toggle),(remote.stopCommand,.stop)
        ]
        for (command,requested) in bindings {
            let target = command.addTarget { [weak self] signal in
                let time = signal.timestamp
                Task { @MainActor in
                    guard let self,self.remoteBinding == binding,self.projectionRemote.revision == revision,
                          self.televisionRemoteID == id,self.televisionCommand == nil,
                          let action = PlayerTelevisionRemotePolicy.action(requested,id:id,current:self.dlna.sessionID,
                              enabled:self.televisionAllowed && !self.dlna.busy,playing:self.dlna.isPlaying),
                          action != .play || !self.interruption.active,
                          self.remoteSession?.receive(session:token,time:time,active:true) == true else { return }
                    await self.performTelevision(action,id:id,binding:binding)
                }
                return .success
            }
            commands.append((command,target))
        }
    }

    private func performTelevision(_ action:PlayerTelevisionRemotePolicy.Action,id:UUID,binding:UUID) async {
        let work = Task { @MainActor [weak self] () -> Bool in
            guard let self,!Task.isCancelled,self.remoteBinding == binding,self.televisionAllowed,
                  self.dlna.sessionID == id,!self.dlna.busy else { return false }
            switch action {
            case .play:
                guard !self.interruption.active else { return false }
                return await self.dlna.play(id)
            case .pause: return await self.dlna.pause(id)
            case .stop: return await self.stopTelevision(id)
            case .toggle: return false // resolved before dispatch
            }
        }
        televisionCommand = work
        refreshTelevisionRemote()
        let timeout = Task {
            do { try await Task.sleep(for:.seconds(8)) }
            catch { return }
            work.cancel()
        }
        let confirmed = await withTaskCancellationHandler(operation:{ await work.value },onCancel:{ work.cancel() })
        timeout.cancel()
        guard remoteBinding == binding else { return }
        televisionCommand = nil
        if confirmed,action == .play,dlna.sessionID == id,televisionAllowed,
           requestedPlay || playing || player.rate > 0 || sound.rate > 0 {
            pause()
        }
        refreshTelevisionRemote()
    }

    var canStepListening:Bool {
        guard audioOnly,let library,library.listener === self,library.activeVideo == nil,
              let historyScope,historyScope.accepts(library.historyScope,loggedIn:library.account?.id),
              owner == library.account?.id,displacedIntent == nil,!interruption.active,
              !live,!busy,!storySwitching,storyPrompt == nil,!usingProjection,
              source != nil,original != nil else { return false }
        return ready || error != nil
    }
    func repeatListenItem() {
        guard canStepListening,ready,error == nil else { return }
        consumedCuts = []
        seek(0)
        play()
    }
    func listenOrderChanged() {
        if audioOnly,controlsThisSession { updateNowPlaying() }
    }
    private func updateNowPlaying() {
        guard controlsThisSession,let library else { return }
        if televisionRemoteID != dlna.sessionID {
            releaseRemote()
            configureRemote()
            return
        }
        televisionTransition = dlna.busy
        remoteUpdateTime = ProcessInfo.processInfo.systemUptime
        remotePlaying = playing
        let center = MPNowPlayingInfoCenter.default()
        let remote = MPRemoteCommandCenter.shared()
        if let televisionRemoteID {
            publishTelevision(televisionRemoteID,remote:remote,center:center)
            return
        }
        let unlocked = !library.privacy.locked && permitsSystemRemote && !dlna.busy
        func permits(_ command:PlayerRemoteCommand) -> Bool {
            unlocked && command.allowed(interrupted:interruption.active,awaitingRoute:audioHandoff != nil)
        }
        let seeking = permits(.play) && acceptsRemoteSeek
        let mode = mediaButtonMode
        func navigation(_ next:Bool,_ target:TrackDestination?) -> MediaButtonMode.Step {
            guard permits(next ? .next : .previous) else { return .unavailable }
            let action = mode.step(next:next,hasTrack:target != nil,live:live)
            if case .skip = action,!seeking { return .unavailable }
            return action
        }
        let nextTarget = adjacentTrack(next:true),previousTarget = adjacentTrack(next:false)
        let forward = navigation(true,nextTarget),backward = navigation(false,previousTarget)
        remoteSession?.publish(previous:backward,next:forward,
            previousTarget:remoteDestination(previousTarget),nextTarget:remoteDestination(nextTarget))
        remote.playCommand.isEnabled = permits(.play) && (ready || busy)
        remote.pauseCommand.isEnabled = permits(.pause)
        remote.togglePlayPauseCommand.isEnabled = permits(.toggle)
        remote.stopCommand.isEnabled = permits(.pause)
        remote.nextTrackCommand.isEnabled = forward != .unavailable
        remote.previousTrackCommand.isEnabled = backward != .unavailable
        remote.changePlaybackPositionCommand.isEnabled = seeking
        remote.skipForwardCommand.isEnabled = seeking
        remote.skipBackwardCommand.isEnabled = seeking
        guard unlocked,ready,error == nil else {
            center.nowPlayingInfo = nil
            return
        }
        let hidden = library.privacy.enabled || UserDefaults.standard.bool(forKey:"privateMode")
        var info:[String:Any] = [
            MPMediaItemPropertyTitle:hidden ? "BiliPai" : label,
            MPNowPlayingInfoPropertyIsLiveStream:live,
            MPNowPlayingInfoPropertyMediaType:(audioOnly ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
            MPNowPlayingInfoPropertyPlaybackRate:playing && !buffering ? rate : Float(0),
            MPNowPlayingInfoPropertyDefaultPlaybackRate:rate
        ]
        if !hidden { info[MPMediaItemPropertyArtist] = source?.name ?? "" }
        if !hidden,portraitPager,let source,let visit = portraitCommandVisit,!visit.finished,
           let route = portraitCommandRoute,route.matches(source),let list = visit.external,
           let index = list.rows.firstIndex(where:{ $0.key == route.slot.key }) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = list.rows.count
        } else if !hidden,let position = remoteQueuePosition(library) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = position.index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = position.count
        }
        if !live,duration.isFinite,duration > 0,clock.isFinite {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = min(duration,max(0,clock))
        }
        center.nowPlayingInfo = info
    }

    private func releaseRemote() {
        remoteBinding = UUID()
        televisionCommand?.cancel()
        televisionCommand = nil
        televisionRemoteID = nil
        televisionTransition = false
        televisionPublication = PlayerTelevisionRemotePolicy()
        let owns = library?.remoteOwner === self
        for (command,target) in commands {
            command.removeTarget(target)
            if owns { command.isEnabled = false }
        }
        commands.removeAll()
        remoteSession = nil
        remoteInbox = nil
        if owns {
            library?.remoteOwner = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    private func configureRemote() {
        guard let library,commands.isEmpty,source != nil,displacedIntent == nil,
              audioOnly ? (library.activeVideo == nil && library.listener === self) : library.activeVideo === self else { return }
        library.remoteOwner?.releaseRemote()
        library.remoteOwner = self
        let token = iteration
        remoteSession = PlayerRemoteSession(token)
        let remote = MPRemoteCommandCenter.shared()
        televisionRemoteID = dlna.sessionID
        if let televisionRemoteID {
            configureTelevision(remote,id:televisionRemoteID,token:token)
            updateNowPlaying()
            return
        }
        let binding = remoteBinding
        let projectionRevision = projectionRemote.revision
        let inbox = PlayerRemoteInbox()
        remoteInbox = inbox
        let bindings:[(MPRemoteCommand,PlayerRemoteCommand)] = [
            (remote.playCommand,.play),(remote.pauseCommand,.pause),(remote.stopCommand,.pause),
            (remote.togglePlayPauseCommand,.toggle),(remote.nextTrackCommand,.next),(remote.previousTrackCommand,.previous),
            (remote.changePlaybackPositionCommand,.seek(0)),(remote.skipForwardCommand,.skip(15)),
            (remote.skipBackwardCommand,.skip(-15))
        ]
        remote.skipForwardCommand.preferredIntervals = [15]
        remote.skipBackwardCommand.preferredIntervals = [15]
        for (command,kind) in bindings {
            let target = command.addTarget { [weak self] signal in
                let arrived = ContinuousClock().now
                let time = signal.timestamp
                let event:PlayerRemoteCommand
                switch kind {
                case .seek:
                    guard let seek = signal as? MPChangePlaybackPositionCommandEvent,seek.positionTime.isFinite else {
                        return .commandFailed
                    }
                    event = .seek(seek.positionTime)
                case .skip(let direction):
                    guard let skip = signal as? MPSkipIntervalCommandEvent,skip.interval.isFinite,skip.interval > 0 else {
                        return .commandFailed
                    }
                    event = .skip(direction < 0 ? -skip.interval : skip.interval)
                default: event = kind
                }
                guard time.isFinite,time >= 0 else { return .commandFailed }
                let mode = event == .next || event == .previous ? MediaButtonMode.current() : nil
                if inbox.enqueue(event,time:time,arrived:arrived,mode:mode) {
                    Task { @MainActor [weak self] in
                        for press in inbox.drain() {
                            guard let self,self.remoteBinding == binding,self.iteration == token,
                                  self.projectionRemote.revision == projectionRevision else { return }
                            if press.mode != nil,!press.permits(self.mediaButtonMode) { continue }
                            self.handleRemote(press.action,token:token,time:press.timestamp,arrived:press.arrived)
                        }
                    }
                }
                return .success
            }
            commands.append((command,target))
        }
        updateNowPlaying()
    }
}

#if DEBUG && targetEnvironment(simulator)
// The request remains pending until the test player switches to the file URL.
private final class DelayedSample:NSObject,AVAssetResourceLoaderDelegate {
    static let address = URL(string:"bilipai-sample://fixture/video.mp4")!
    private(set) var requested = false
    func resourceLoader(_ resourceLoader:AVAssetResourceLoader,shouldWaitForLoadingOfRequestedResource loadingRequest:AVAssetResourceLoadingRequest) -> Bool {
        requested = true
        return true
    }
}

extension Transport {
    // Only a fresh guest simulator fixture may add a temporary attachment.
    // Re-read it with the cache reader used by a real disconnected player.
    private func exerciseOfflineSnapshot(_ item:Media) async throws -> String {
        guard SampleTransfer.enabled,var copy = localCopy,copy.id == item.key,
              copy.resources != nil,copy.resources?.hasSponsorSnapshot != true,
              item.key == SampleTransfer.sample.key,offline,!playing,abs(clock-12) < 0.3
        else { throw Failure("需要暂停的离线双轨样本") }
        let row = SponsorSegment(start:10,end:13,category:"jumpscare",action:"mute",uuid:"offline-sample")
        var config = SponsorBlockConfig()
        config.enabled = true
        config.dataSourceMode = .remoteOnly
        config.userID = String(repeating:"Z",count:32)
        config.behaviors["jumpscare"] = SponsorBehavior.automatic.rawValue
        guard let bytes = OfflineSponsorPolicy.encode([row],for:item,config:config) else {
            throw Failure("离线片段写入数据无效")
        }
        let file = copy.folder.appendingPathComponent(OfflineSponsorPolicy.file)
        try bytes.write(to:file,options:.withoutOverwriting)
        let prior = sponsorConfig
        defer {
            try? FileManager.default.removeItem(at:file)
            sponsorConfig = prior
            publishSponsorRows([])
        }
        copy.resources?.hasSponsorSnapshot = true
        let library = LocalSponsorLibrary()
        let rows = await CacheTransfer.offlineSponsor(copy,config:config,library:library,duration:duration)
        guard rows == [row],!config.canReadServer(offline:true) else { throw Failure("未读回离线片段") }
        sponsorConfig = config
        publishSponsorRows(rows)
        for _ in 0..<40 {
            if sponsorMuted { break }
            try await Task.sleep(for:.milliseconds(80))
        }
        guard sponsorMuted,player.volume == 0,sound.volume == 0,!playing else { throw Failure("缓存静音片段未生效") }
        let muted = [player.volume,sound.volume].filter { $0 == 0 }.count
        var changed = config
        changed.serverURL = SponsorBlock.backupBase
        let ignored = await CacheTransfer.offlineSponsor(copy,config:changed,library:library,duration:duration)
        sponsorConfig = changed
        publishSponsorRows(ignored)
        let restored = [player.volume,sound.volume].filter { abs($0-0.45) < 0.01 }.count
        guard ignored.isEmpty,!sponsorMuted,restored == 2,!playing else { throw Failure("更换服务后旧静音未解除") }
        try Data("{".utf8).write(to:file,options:.atomic)
        let corrupt = await CacheTransfer.offlineSponsor(copy,config:config,library:library,duration:duration)
        guard corrupt.isEmpty,abs(clock-12) < 0.3,player.rate == 0,sound.rate == 0 else {
            throw Failure("损坏的离线片段影响了播放")
        }
        let supplement = try await exerciseSupplement(copy,config:config,bytes:bytes,expected:rows)
        return "Snapshot pid=\(ProcessInfo.processInfo.processIdentifier) bytes=\(bytes.count) rows=\(rows.count) changed=\(ignored.count) corrupt=\(corrupt.count) muted=\(muted) restored=\(restored). " + supplement
    }

    private func exerciseSupplement(_ copy:SavedVideo,config:SponsorBlockConfig,bytes:Data,
                                    expected:[SponsorSegment]) async throws -> String {
        enum IndexFailure:Error { case simulated }
        let oldFile = copy.folder.appendingPathComponent(OfflineSponsorPolicy.attachment(copy))
        var attempted:URL?
        do {
            _ = try CacheTransfer.installSponsor(bytes,for:copy,current:copy,config:config) { staged in
                attempted = staged.folder.appendingPathComponent(OfflineSponsorPolicy.attachment(staged))
                throw IndexFailure.simulated
            }
            throw Failure("索引写入失败时不应发布新附件")
        } catch IndexFailure.simulated {}
        guard let attempted,!FileManager.default.fileExists(atPath:attempted.path),
              try Data(contentsOf:oldFile) == Data("{".utf8) else { throw Failure("索引失败后未保留旧附件") }
        var savedRevision:UUID?
        let next = try CacheTransfer.installSponsor(bytes,for:copy,current:copy,config:config) {
            savedRevision = $0.resources?.sponsorRevision
        }
        let newFile = next.folder.appendingPathComponent(OfflineSponsorPolicy.attachment(next))
        defer { try? FileManager.default.removeItem(at:newFile) }
        let deny = SponsorSegmentLoader(sender:{ _ in throw Failure("已补齐的缓存不应重复联网") })
        let duplicate = try await CacheTransfer.supplement(next,config:config,wifi:true,loader:deny)
        let saved = await CacheTransfer.offlineSponsor(next,config:config,library:LocalSponsorLibrary(),duration:duration)
        guard savedRevision != nil,savedRevision == next.resources?.sponsorRevision,duplicate == nil,
              !FileManager.default.fileExists(atPath:oldFile.path),saved == expected,
              abs(clock-12) < 0.3,!playing else { throw Failure("补齐后缓存、播放位置或状态不一致") }
        return "Supplement saved=\(saved.count) rollback=1 repeat=0."
    }

    // No server calls or changes to user settings or the persistent cache index.
    func exerciseSponsorPlayback() async throws -> String {
        guard SampleTransfer.enabled,offline,source?.key == SampleTransfer.sample.key,hasSeparateAudio,
              let item = source,library?.account == nil,!sponsorConfig.enabled else {
            throw Failure("需要新的访客离线双轨环境")
        }
        pause()
        let baseline = volume
        let savedConfig = sponsorConfig
        defer {
            dismissSponsorSkip()
            sponsorSegments = []
            sponsorCursor = SponsorCursor()
            sponsorConfig = savedConfig
            sponsorMarker = nil
            applySponsorMute()
            adjustVolume(baseline - volume)
        }
        sponsorConfig.enabled = true
        sponsorConfig.dataSourceMode = .localOnly
        var test = LocalSponsorLibrary()
        try test.save([SponsorSegmentDraft(startMs:3000,endMs:8500,category:"jumpscare",actionType:"mute")],
                      for:item,duration:duration,now:1)
        sponsorSegments = SponsorResolution.segments(remote:[],local:test.query(item,duration:duration),
                                                     config:sponsorConfig,duration:duration)
        guard sponsorSegments.count == 1, sponsorConfig.activeServer.isEmpty else { throw Failure("本地片段未就绪") }
        seek(5)
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(110))
            if pendingSeek == nil,sponsorMuted { break }
        }
        guard sponsorMuted,abs(clock-5) < 0.3,!player.isMuted,!sound.isMuted,
              player.volume == 0,sound.volume == 0 else { throw Failure("未在原位置静音两条音轨") }
        adjustVolume(0.45 - volume)
        guard sound.volume == 0,player.volume == 0 else { throw Failure("调节音量不应解除片段静音") }
        setUserMute(true)
        defer { setUserMute(false) }
        seek(12)
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(110))
            if pendingSeek == nil,!sponsorMuted,abs(clock-12) < 0.3 { break }
        }
        guard !sponsorMuted,abs(player.volume-0.45) < 0.01,abs(sound.volume-0.45) < 0.01,
              abs(clock-12) < 0.3,!playing else { throw Failure("跳出片段后音量或暂停状态不一致") }
        guard player.isMuted,sound.isMuted,userMuted else { throw Failure("片段结束时未保留手动静音") }
        setUserMute(false)
        let attachment = try await exerciseOfflineSnapshot(item)
        let row = SponsorSegment(start:14,end:19,category:"sponsor",action:"skip",uuid:"local-undo",local:true)
        sponsorConfig.skipToast = true
        sponsorConfig.skipUndoBannerEnabled = true
        sponsorConfig.behaviors["sponsor"] = SponsorBehavior.automatic.rawValue
        sponsorSegments = [row]
        seek(15)
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(110))
            if pendingSeek == nil,abs(clock-15) < 0.3 { break }
        }
        try await Task.sleep(for:.milliseconds(650))
        guard pendingSeek == nil,lastSponsorSkip == nil,abs(clock-15) < 0.3,!playing,
              player.rate == 0,sound.rate == 0 else { throw Failure("暂停定位时意外自动跳过片段") }
        play()
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(80))
            if pendingSeek == nil,lastSponsorSkip == row,abs(clock-19) < 0.5 { break }
        }
        pause()
        guard pendingSeek == nil,lastSponsorSkip == row,abs(clock-19) < 0.5,!playing else { throw Failure("恢复播放后未自动跳到片段末尾") }
        undoSponsorSkip()
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(110))
            if pendingSeek == nil,abs(clock-14) < 0.3 { break }
        }
        try await Task.sleep(for:.milliseconds(850))
        guard lastSponsorSkip == nil,abs(clock-14) < 0.3,!playing else { throw Failure("撤销后重复跳过或意外播放") }
        play()
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(110))
            if hasAdvancingTracks,clock > 14.4,clock < 19,lastSponsorSkip == nil { return attachment }
        }
        throw Failure("片段测试后无法继续双轨播放")
    }

    func exerciseLocalProjection() async throws {
        guard SampleTransfer.enabled,offline,canPrepareProjection,!player.allowsExternalPlayback else {
            throw Failure("缓存分轨未正确隔离")
        }
        pause()
        let moment = clock
        try await prepareProjection()
        guard let path = projectionExport?.files.first,usingProjection,player.allowsExternalPlayback,
              sound.currentItem == nil else { throw Failure("投屏合并失败") }
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(160))
            if player.currentItem?.status == .readyToPlay && abs(clock-moment) < 0.45 { break }
        }
        guard !playing,abs(clock-moment) < 0.45,player.rate == 0 else { throw Failure("投屏未保持暂停位置") }
        play()
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(160))
            if hasAdvancingTracks,clock > moment+0.65 { break }
        }
        guard usingProjection,hasAdvancingTracks,clock > moment+0.65 else { throw Failure("合并线路未能播放") }
        let back = clock
        restoreLocalTracks()
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(160))
            if hasAdvancingTracks,clock > back+0.65 { break }
        }
        guard hasAdvancingTracks,clock > back+0.65,separateSound,!player.allowsExternalPlayback,
              !FileManager.default.fileExists(atPath:path.path) else { throw Failure("本机分轨恢复或清理失败") }
    }
    func exerciseLoopback(_ library:Library) async throws {
        guard ProcessInfo.processInfo.arguments.contains("--loopback"),library.account == nil,
              let text = try? String(contentsOf:SampleTransfer.file("http-port.txt"),encoding:.ascii),
              let port = UInt16(text),port >= 1024 else { throw Failure("未找到本机样本服务") }
        self.library = library
        samplePort = port
        source = SampleTransfer.sample; original = source; duration = 30
        let low = SampleTransfer.origin + "low.mp4"
        let high = SampleTransfer.origin + "high.mp4"
        let missing = SampleTransfer.origin + "missing.mp4"
        let audio = SampleTransfer.origin + "sound.m4a"
        func sources(failFirst:Bool) throws -> Streams {
            let videos:[[String:Any]] = [
                ["id":80,"baseUrl":high,"codecs":"avc1"],
                ["id":16,"baseUrl":failFirst ? missing : low,"backupUrl":failFirst ? [low] : [],"codecs":"avc1"]
            ]
            let dash:[String:Any] = ["duration":30,"video":videos,
                                     "audio":[["id":30232,"baseUrl":audio,"bandwidth":96000]]]
            return try Streams(Wire(["dash":dash]))
        }
        let small = CGSize(width:160,height:90), large = CGSize(width:320,height:180)
        func verify(_ size:CGSize,at time:Double,paused:Bool = false) async throws {
            for _ in 0..<105 {
                try await Task.sleep(for:.milliseconds(150))
                if error != nil { break }
                guard let video = player.currentItem,video.status == .readyToPlay,
                      let audio = sound.currentItem,audio.status == .readyToPlay,
                      video.presentationSize == size,firstFrame,pendingSeek == nil else { continue }
                if paused {
                    if !requestedPlay,player.rate == 0,sound.rate == 0,abs(clock-time) < 0.35,
                       abs(video.currentTime().seconds-time) < 0.35,abs(audio.currentTime().seconds-time) < 0.35 { return }
                } else if hasAdvancingTracks,clock >= time+0.6,clock < time+10 { return }
            }
            let actual = player.currentItem?.presentationSize ?? .zero
            throw Failure("画质验证失败 expected=\(size) actual=\(actual) paused=\(paused) first=\(firstFrame) anchor=\(time)")
        }
        let initial = try sources(failFirst:true)
        let first = initial.select(16)
        guard first.urls.map(\.absoluteString) == [missing,low] else { throw Failure("未选择预期的首选和备用地址") }
        streams = initial
        install(track:first,streams:initial,jump:2,autoplay:true)
        try await verify(small,at:2)
        guard videoHosts.map(\.absoluteString) == [low],quality == 16 else { throw Failure("未走同档备用线路") }
        pause()
        seek(13)
        try await verify(small,at:13,paused:true)
        // Only the initial request should take the failing route.
        streams = try sources(failFirst:false)
        changeQuality(80)
        try await verify(large,at:13,paused:true)
        guard quality == 80 else { throw Failure("暂停时未选中高档") }
        play()
        try await verify(large,at:13)
        let anchor = clock
        changeQuality(16)
        try await verify(small,at:anchor)
        guard quality == 16 else { throw Failure("播放中未恢复低档") }
    }

    func exerciseRecovery(_ library:Library) async throws -> String {
        guard ProcessInfo.processInfo.arguments.contains("--recovery"),library.account == nil else {
            throw Failure("只能在空白模拟器中运行")
        }
        self.library = library
        source = SampleTransfer.sample; original = source; duration = 30
        streams = try SampleTransfer.sources()
        let slow = DelayedSample.address
        let good = SampleTransfer.file(SampleTransfer.video)
        let missing = SampleTransfer.file("missing.m4a")
        let audio = SampleTransfer.file(SampleTransfer.audio)
        videoHosts = [slow,good]; audioHosts = [audio]
        let start = ProcessInfo.processInfo.systemUptime
        install(video:slow,audio:audio,jump:3,autoplay:true)
        for _ in 0..<130 {
            try await Task.sleep(for:.milliseconds(150))
            if error != nil || videoHosts.count == 1 { break }
        }
        let timeout = ProcessInfo.processInfo.systemUptime-start
        guard delayedSample.requested,videoHosts == [good],timeout >= 5,timeout < 30,error == nil else {
            throw Failure("起播切线失败，等待 \(Int(timeout)) 秒，视频线路 \(videoHosts.count)，状态 \(player.timeControlStatus.rawValue)")
        }
        for _ in 0..<95 {
            if error != nil || (hasAdvancingTracks && clock >= 4) { break }
            try await Task.sleep(for:.milliseconds(150))
        }
        guard requestedPlay,hasAdvancingTracks,clock >= 4,audioHosts == [audio] else {
            throw Failure("视频切线后未能恢复双轨 wants=\(requestedPlay) buffering=\(buffering) clock=\(clock)")
        }
        pause()
        // A stalled secondary resource must not reset the healthy video item.
        audioHosts = [slow,audio]
        let audioStart = ProcessInfo.processInfo.systemUptime
        install(video:good,audio:slow,jump:2,autoplay:true)
        let healthyPicture = player.currentItem
        let blockedSound = sound.currentItem
        for _ in 0..<126 {
            try await Task.sleep(for:.milliseconds(150))
            if error != nil || (audioHosts == [audio] && hasAdvancingTracks && clock >= 8) { break }
        }
        guard error == nil,ProcessInfo.processInfo.systemUptime-audioStart >= 5,
              player.currentItem === healthyPicture,sound.currentItem !== blockedSound,
              firstFrame,hasAdvancingTracks,audioHosts == [audio],clock >= 8 else {
            throw Failure("音轨等待超时后未保留视频并恢复播放")
        }
        pause()
        audioHosts = [missing,audio]
        install(video:good,audio:missing,jump:12,autoplay:false)
        let pausedPicture = player.currentItem
        for _ in 0..<140 {
            try await Task.sleep(for:.milliseconds(150))
            if error != nil || (audioHosts == [audio] && sound.currentItem?.status == .readyToPlay &&
                                player.currentItem?.status == .readyToPlay && abs(clock-12) < 0.6) { break }
        }
        guard error == nil,player.currentItem === pausedPicture,audioHosts == [audio],videoHosts == [good],!playing,
              sound.rate == 0,abs(clock-12) < 0.6 else { throw Failure("暂停时音频切线未保留暂停和进度") }
        play()
        for _ in 0..<90 {
            if error != nil || (hasAdvancingTracks && clock >= 14) { break }
            try await Task.sleep(for:.milliseconds(150))
        }
        guard hasAdvancingTracks,clock >= 14 else { throw Failure("切线后双轨未同步") }
        // Scrub the *primary* AVPlayer just like AVKit, without calling our own seek().
        pause()
        for second in [19,4,16] {
            player.seek(to:CMTime(seconds:Double(second),preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero,completionHandler:{ _ in })
        }
        player.isMuted = true
        for _ in 0..<60 {
            try await Task.sleep(for:.milliseconds(120))
            if sound.isMuted && abs(clock-16) < 0.25 && abs(sound.currentTime().seconds-16) < 0.25 { break }
        }
        guard sound.isMuted,sound.rate == 0,player.rate == 0,abs(clock-16) < 0.25,
              abs(sound.currentTime().seconds-16) < 0.25 else { throw Failure("系统暂停拖动或静音未传递到音轨") }
        player.isMuted = false
        speed(1.5)
        play()
        for _ in 0..<60 {
            try await Task.sleep(for:.milliseconds(120))
            if !sound.isMuted && hasAdvancingTracks && clock >= 17 && abs(sound.currentTime().seconds-clock) < 0.32 { break }
        }
        guard !sound.isMuted,hasAdvancingTracks,clock >= 17,abs(sound.currentTime().seconds-clock) < 0.32,
              abs(sound.rate-1.5) < 0.01 else { throw Failure("连续拖动后恢复倍速和声音失败") }
        pause()
        let anchor = player.currentTime().seconds
        guard anchor.isFinite,abs(clock-anchor) < 0.12,abs(requestedTime-anchor) < 0.12 else {
            throw Failure("暂停时进度未更新 video=\(anchor) clock=\(clock) retry=\(requestedTime)")
        }
        for offset in [-250,250,0] {
            calibrate(offset)
            for _ in 0..<50 {
                try await Task.sleep(for:.milliseconds(110))
                if abs(sound.currentTime().seconds-audioTarget(anchor)) < 0.05 { break }
            }
            let video = player.currentTime().seconds
            let audio = sound.currentTime().seconds
            guard abs(clock-anchor) < 0.12,abs(video-anchor) < 0.12,abs(audio-audioTarget(anchor)) < 0.05,
                  sound.rate == 0,player.rate == 0,syncOffset == offset else {
                throw Failure("暂停校准错误 anchor=\(anchor) video=\(video) clock=\(clock) audio=\(audio) target=\(audioTarget(anchor)) offset=\(syncOffset)")
            }
        }
        // Use the same pair of pinned tracks for two renditions. This checks player
        // replacement and timing rather than claiming a change of resolution.
        let videoURL = SampleTransfer.origin + SampleTransfer.video
        let audioURL = SampleTransfer.origin + SampleTransfer.audio
        // Inject a decoder error without requiring the simulator to decode AV1.
        // The fallback must render the real pinned AVC and keep the paused clock.
        let codecFault = try Streams(Wire(["dash":["duration":30,
            "video":[["id":16,"baseUrl":SampleTransfer.origin+"failed-av1","codecs":"av01"],
                     ["id":16,"baseUrl":videoURL,"codecs":"avc1"]],
            "audio":[["id":30232,"baseUrl":audioURL,"bandwidth":96000]]]]),
            preference:TrackPreference(first:.av1,second:.avc),available:[.avc,.av1])
        streams = codecFault
        currentVideo = codecFault.select(16)
        videoHosts = currentVideo?.urls ?? []
        let decodeError = NSError(domain:AVFoundationErrorDomain,code:AVError.Code.decodeFailed.rawValue)
        let wrapped = NSError(domain:"sample",code:1,userInfo:[NSUnderlyingErrorKey:decodeError])
        guard currentCodec == .av1,Self.decoderFailed(wrapped),!Self.decoderFailed(URLError(.timedOut) as NSError) else {
            throw Failure("未区分解码与网络故障")
        }
        let failedItem = player.currentItem
        handleFailure(video:true,sound:false,error:wrapped,status:0)
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(140))
            if error != nil || (firstFrame && pendingSeek == nil && sound.currentItem?.status == .readyToPlay &&
                abs(sound.currentTime().seconds-anchor) < 0.35) { break }
        }
        guard error == nil,currentCodec == .avc,codecs.failed == [.av1],codecHint != nil,
              player.currentItem !== failedItem,firstFrame,quality == 16,abs(clock-anchor) < 0.35,
              abs(sound.currentTime().seconds-anchor) < 0.35,player.rate == 0,sound.rate == 0 else {
            throw Failure("注入解码错误后未能保留暂停进度或切换至 AVC")
        }
        let output = try await exercisePausedOutput()
        let matrix = try Streams(Wire(["dash":["duration":30,
            "video":[["id":80,"baseUrl":videoURL,"codecs":"avc1"],["id":16,"baseUrl":videoURL,"codecs":"avc1"]],
            "audio":[["id":30232,"baseUrl":audioURL,"bandwidth":96000]]]]))
        streams = matrix
        let before = player.currentItem
        changeQuality(80)
        for _ in 0..<85 {
            try await Task.sleep(for:.milliseconds(140))
            if abs(clock-anchor) < 0.3 && sound.currentItem?.status == .readyToPlay && player.currentItem?.status == .readyToPlay { break }
        }
        guard player.currentItem !== before,quality == 80,abs(clock-anchor) < 0.3,player.rate == 0,sound.rate == 0 else {
            throw Failure("暂停切换画质时进度错误")
        }
        play()
        for _ in 0..<70 {
            try await Task.sleep(for:.milliseconds(130))
            if hasAdvancingTracks,clock >= anchor+0.6 { break }
        }
        guard hasAdvancingTracks else { throw Failure("切换画质后无法继续播放") }
        let next = clock
        changeQuality(16)
        for _ in 0..<85 {
            try await Task.sleep(for:.milliseconds(140))
            if hasAdvancingTracks,clock > next+0.6 { break }
        }
        guard hasAdvancingTracks,quality == 16,clock > next+0.6,abs(player.rate-1.5) < 0.01 else {
            throw Failure("播放中切换画质后未能同步双轨或倍速")
        }
        pause()
        let moment = clock
        speed(1.25)
        pressSpeed(2)
        lockSpeed()
        releaseSpeed()
        try await Task.sleep(for:.milliseconds(380))
        guard heldRate.locked,rate == 2,player.rate == 0,sound.rate == 0,abs(clock-moment) < 0.12 else {
            throw Failure("暂停调速或锁速后改变了进度")
        }
        releaseSpeed(force:true)
        guard rate == 1.25,!heldRate.locked else { throw Failure("未恢复长按前的速度") }
        play()
        for _ in 0..<40 {
            try await Task.sleep(for:.milliseconds(120))
            if hasAdvancingTracks,clock > moment+0.45 { break }
        }
        guard hasAdvancingTracks,clock > moment+0.45,abs(sound.rate-1.25) < 0.01 else { throw Failure("解除锁速后未恢复双轨") }
        pressSpeed(2)
        lockSpeed()
        speed(1.5)
        releaseSpeed(force:true)
        guard !heldRate.locked,rate == 1.5,player.defaultRate == 1.5,sound.defaultRate == 1.5 else {
            throw Failure("手动调速未解除锁定或更新双轨默认速度")
        }
        // AVFoundation may be correcting a seek exactly at the old 450 ms sample.
        // Require the requested rate then, and prove both clocks advance in sync
        // for consecutive observations within a bounded settling period.
        try await Task.sleep(for:.milliseconds(450))
        guard !heldRate.locked,rate == 1.5,abs(player.rate-1.5) < 0.01,abs(sound.rate-1.5) < 0.01 else {
            throw Failure("手动调速后双轨未保持 1.5 倍速")
        }
        var consecutive = 0
        var lastVideo = player.currentTime().seconds
        var lastAudio = sound.currentTime().seconds
        var timing:[String] = []
        for _ in 0..<20 {
            try await Task.sleep(for:.milliseconds(120))
            let pictureTime = player.currentTime().seconds
            let audioTime = sound.currentTime().seconds
            let synchronized = hasAdvancingTracks && !heldRate.locked && rate == 1.5 &&
                abs(player.rate-1.5) < 0.01 && abs(sound.rate-1.5) < 0.01 &&
                abs(pictureTime-audioTime) < 0.25 && pictureTime > lastVideo && audioTime > lastAudio
            let delta = String(format:"%.3f",pictureTime-audioTime)
            timing.append("\(delta)/\(audioSeek == nil ? 0 : 1)/\(hasAdvancingTracks ? 1 : 0)")
            consecutive = synchronized ? consecutive+1 : 0
            if consecutive >= 3 { break }
            lastVideo = pictureTime
            lastAudio = audioTime
        }
        guard consecutive >= 3 else { throw Failure("手动调速后双轨未持续同步前进 \(timing.joined(separator:","))") }
        // The upstream M4A and MP4 each contain exactly one elementary track.
        // Both can advance their clocks even in the wrong player.
        for badVideo in [true,false] {
            pause()
            videoHosts = badVideo ? [audio,good] : [good]
            audioHosts = badVideo ? [audio] : [good,audio]
            install(video:videoHosts[0],audio:audioHosts[0],jump:3,autoplay:true)
            let oldPicture = player.currentItem
            let oldSound = sound.currentItem
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(140))
                if error != nil || (sound.currentItem !== oldSound && firstFrame && hasAdvancingTracks) { break }
            }
            guard error == nil,videoHosts == [good],audioHosts == [audio],sound.currentItem !== oldSound,
                  (player.currentItem !== oldPicture) == badVideo,
                  firstFrame,hasAdvancingTracks,clock >= 3,abs(player.rate-1.5) < 0.01,
                  sound.currentItem?.tracks.contains(where:{ $0.isEnabled && $0.assetTrack?.mediaType == .audio }) == true else {
                throw Failure("无有效\(badVideo ? "画面" : "声音")时未换到双轨 frame=\(firstFrame) videoCount=\(videoHosts.count) audioCount=\(audioHosts.count)")
            }
        }
        // The requested standard track has no backup URL. Move to another
        // ordinary option without changing the user's preference or video.
        pause()
        let fallback = try Streams(Wire(["dash":["duration":30,
            "video":[["id":16,"baseUrl":videoURL,"codecs":"avc1"]],
            "audio":[["id":30280,"baseUrl":SampleTransfer.origin+"missing-audio","bandwidth":192000],
                     ["id":30232,"baseUrl":audioURL,"bandwidth":96000]]]]))
        streams = fallback
        audioRequest = 30280
        install(track:fallback.select(16),streams:fallback,jump:2,autoplay:true)
        let originalPicture = player.currentItem
        for _ in 0..<85 {
            try await Task.sleep(for:.milliseconds(140))
            if error != nil || (currentAudio?.id == 30232 && firstFrame && hasAdvancingTracks && clock > 3.5) { break }
        }
        guard currentAudio?.id == 30232,audioRequest == 30280,player.currentItem === originalPicture,
              hasAdvancingTracks,firstFrame,clock > 3.5 else { throw Failure("普通音轨降档时未保留画面或选择") }
        interruptionBegan()
        let stopped = clock
        try await Task.sleep(for:.milliseconds(280))
        guard !playing,player.rate == 0,sound.rate == 0,abs(clock-stopped) < 0.12 else { throw Failure("音频中断时没有同步暂停") }
        interruptionEnded(allowed:true)
        for _ in 0..<50 {
            try await Task.sleep(for:.milliseconds(120))
            if hasAdvancingTracks && clock > stopped+0.5 { break }
        }
        guard hasAdvancingTracks,clock > stopped+0.5 else { throw Failure("允许恢复后双轨未继续播放") }
        interruptionBegan()
        pause()
        interruptionEnded(allowed:true)
        guard !playing,player.rate == 0,sound.rate == 0 else { throw Failure("手动暂停后不应自动恢复") }
        play()
        guard requestedPlay else { throw Failure("未能开始禁止恢复测试") }
        interruptionBegan()
        interruptionEnded(allowed:false)
        interruptionEnded(allowed:true)
        try await Task.sleep(for:.milliseconds(250))
        guard !playing,!requestedPlay,player.rate == 0,sound.rate == 0 else {
            throw Failure("系统不建议恢复时不应由迟到通知重新播放")
        }
        let flac = try await exerciseAudioFormats()
        let starts = try await exerciseCachedParts(library,video:good,audio:audio)
        // Leave the preview on a valid advancing pair after the temporary cache was removed.
        source = SampleTransfer.sample; original = source; duration = 30
        streams = matrix
        install(track:matrix.select(16),streams:matrix,jump:6,autoplay:true)
        for _ in 0..<80 {
            try await Task.sleep(for:.milliseconds(125))
            if error != nil || (firstFrame && hasAdvancingTracks && clock > 6.5) { break }
        }
        guard firstFrame,hasAdvancingTracks,clock > 6.5,quality == 16 else { throw Failure("缓存测试后无法恢复双轨播放") }
        let discovery = try await exerciseQualityDiscovery()
        let pulses = try await exerciseVibration()
        let exitTrace = try await exerciseExitBehavior()
        return [starts.sessions,output,discovery,starts.faults,flac,pulses,exitTrace].joined(separator:" ")
    }

    // Simulate the phase input, not AVPlayer. Keep both original items and
    // verify an explicit pause survives all five preference changes.
    private func exerciseExitBehavior() async throws -> String {
        guard hasAdvancingTracks,let video = player.currentItem,let audio = sound.currentItem,
              !inPictureInPicture,!requestingPicture,!audioOnly else { throw Failure("退出策略测试需要双轨播放") }
        let prior = PlaybackExitBehavior.read()
        defer { applyExitBehavior(prior) }
        let commands = playCommands
        let continuing = PlaybackExitBehavior.allCases.filter { $0 != .stop }
        for mode in continuing {
            applyExitBehavior(mode,backgrounded:true)
            guard player.audiovisualBackgroundPlaybackPolicy == .continuesIfPossible,
                  sound.audiovisualBackgroundPlaybackPolicy == .continuesIfPossible,playing,requestedPlay else {
                throw Failure("后台模式误停了播放")
            }
        }
        applyExitBehavior(.stop,backgrounded:true)
        for _ in 0..<40 {
            if pendingSeek == nil,audioSeek == nil,player.rate == 0,sound.rate == 0 { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        let a = video.currentTime().seconds,b = audio.currentTime().seconds
        guard !playing,!requestedPlay,player.audiovisualBackgroundPlaybackPolicy == .pauses,
              sound.audiovisualBackgroundPlaybackPolicy == .pauses,a.isFinite,b.isFinite,
              a > 0,b > 0,abs(a-b) < 0.05 else { throw Failure("退出停止模式没有同时暂停两轨") }
        for mode in PlaybackExitBehavior.allCases { applyExitBehavior(mode) }
        try await Task.sleep(for:.milliseconds(650))
        let extra = playCommands-commands
        guard player.currentItem === video,sound.currentItem === audio,extra == 0,!playing,!requestedPlay,
              player.rate == 0,sound.rate == 0,abs(a-video.currentTime().seconds) < 0.05,
              abs(b-audio.currentTime().seconds) < 0.05 else { throw Failure("切换离开播放页设置改变了暂停状态") }
        applyExitBehavior(prior)
        play()
        for _ in 0..<60 {
            if hasAdvancingTracks,video.currentTime().seconds > a+0.15,audio.currentTime().seconds > b+0.15 { break }
            try await Task.sleep(for:.milliseconds(80))
        }
        let resumes = playCommands-commands
        guard hasAdvancingTracks,resumes == 1,video.currentTime().seconds > a+0.15,audio.currentTime().seconds > b+0.15
        else { throw Failure("切换离开播放页设置后手动恢复未正常起播") }
        let v = Int((a*1000).rounded()),s = Int((b*1000).rounded())
        return "Exit pid=\(ProcessInfo.processInfo.processIdentifier) simulated=1 modes=\(PlaybackExitBehavior.allCases.count) keep=\(continuing.count) paused=\(v)/\(s) plays=\(extra) resumed=\(resumes)."
    }

    // Actual AVPlayer clocks and task cancellation. Only the track response
    // and the actuator are replaced on Simulator.
    private func exerciseVibration() async throws -> String {
        typealias Source = OfficialVibration.Source
        guard let url = Source.file("https://i0.hdslb.com/bfs/vibration/fixture.he"),
              let a = Source(bv:"BV0000000001",cid:1,primary:url,fallback:nil),
              let b = Source(bv:"BV0000000001",cid:2,primary:url,fallback:nil),
              vibrationPosition() != nil,hasAdvancingTracks else { throw Failure("振动时钟不可用") }
        let probe = OfficialVibrationPlayer()
        defer { probe.clear() }
        var reads = 0
        var staleReturned = false
        var notices = 0
        var stops = 0
        var positions:[Int] = []
        var scheduled = -1
        probe.record = { [weak self] event in
            if let event {
                scheduled = event.ms
                positions.append(self?.vibrationPosition() ?? -1)
            } else { stops += 1 }
        }
        probe.fixture = { [weak self] _ in
            reads += 1
            if reads == 1 {
                try? await Task.sleep(for:.seconds(15))
                staleReturned = true
                return [.init(ms:0,duration:0,intensity:0.1,sharpness:0.1)]
            }
            guard let point = self?.vibrationPosition() else { return [] }
            let json = #"{"Pattern":[{"Type":"continuous","RelativeTime":\#(point+240),"Duration":600}]}"#
            return OfficialVibration.timeline(Data(json.utf8))
        }
        func attach(_ target:Source) {
            probe.load(target,position:{ [weak self] in self?.vibrationPosition() },
                       notify:{ notices += 1 })
        }
        attach(a)
        for _ in 0..<50 {
            if reads == 1 { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        guard reads == 1 else { throw Failure("未开始加载第一条振动轨") }
        attach(b)
        attach(b)
        for _ in 0..<120 {
            if !positions.isEmpty && staleReturned { break }
            try await Task.sleep(for:.milliseconds(28))
        }
        guard let hit = positions.first,positions.count == 1,(0...250).contains(hit-scheduled),
              staleReturned,reads == 2,notices == 1,probe.source == b,hasAdvancingTracks
        else { throw Failure("振动触发异常 \(reads)/\(notices) 计划 \(scheduled) 实际 \(positions)") }
        pause()
        try await Task.sleep(for:.milliseconds(250))
        guard stops == 1,positions.count == 1,vibrationPosition() == nil,player.rate == 0,sound.rate == 0
        else { throw Failure("暂停时仍在触发振动") }
        probe.clear()
        play()
        for _ in 0..<60 {
            if hasAdvancingTracks,let current = vibrationPosition(),current > hit+150 { break }
            try await Task.sleep(for:.milliseconds(80))
        }
        guard hasAdvancingTracks,let after = vibrationPosition(),after > hit+150,
              probe.source == nil,positions.count == 1,notices == 1,stops == 1
        else { throw Failure("清除振动轨后双轨播放或事件计数异常") }
        return "Vibration pid=\(ProcessInfo.processInfo.processIdentifier) simulated=1 cid=\(a.cid)>\(b.cid) reads=\(reads) stale=0 times=\(scheduled)/\(hit)/\(after) hits=\(positions.count) stops=\(stops) notices=\(notices)."
    }

    private func exerciseQualityDiscovery() async throws -> String {
        let initial = try Streams(Wire(["support_formats":[["quality":120],["quality":80],["quality":64]],
            "dash":["duration":30,"video":[["id":120,"codecs":"avc1","baseUrl":"https://fixture.invalid/120"]],
                    "audio":[["id":30232,"baseUrl":"https://fixture.invalid/audio"]]]]))
        let lower = try Streams(Wire(["dash":["video":[
            ["id":80,"codecs":"avc1","baseUrl":"https://fixture.invalid/80"],
            ["id":80,"codecs":"hev1","baseUrl":"https://fixture.invalid/80h"]
        ]]]),available:[.hevc,.avc])
        guard initial.supplement(target:120) == .background(80),
              initial.supplement(target:80) == .beforeStart(80) else { throw Failure("起播目录选择错误") }
        let enriched = try await initial.enriched(at:80) { tier in
            guard tier == 80 else { throw Failure("补查档位错误") }
            return lower
        }
        let failed = try await initial.enriched(at:80) { _ in throw Failure("模拟可选目录被拒绝",412) }
        let av1 = try Streams(Wire(["support_formats":[["quality":120],["quality":80],["quality":64]],
            "dash":["duration":30,"video":[["id":120,"codecs":"av01","baseUrl":"https://fixture.invalid/av1"]],
                    "audio":[["id":30232,"baseUrl":"https://fixture.invalid/audio"]]]]),available:[.av1])
        let compatible = try await av1.resolvingCodec([.avc]) { tier in
            guard tier == 80 else { throw Failure("未按需查询低一档") }
            return lower
        }
        guard compatible?.variants.map(\.id) == [80],compatible?.sounds == av1.sounds,
              compatible?.response == av1.response else { throw Failure("首轨不可解码时未保留原音轨") }
        do {
            _ = try await av1.resolvingCodec([.avc]) { _ in throw Failure("模拟必需档位被拒绝",412) }
            throw Failure("拒绝响应被当成普通缺轨")
        } catch let denied as Failure where denied.code == 412 {}
        let existing = try await av1.resolvingCodec([.av1]) { _ in throw Failure("已有可用编码不应再请求") }
        guard existing?.variants == av1.variants else { throw Failure("已有编码被替换") }
        guard enriched.choices.map(\.id) == [120,80],enriched.variants.count == 3,
              enriched.sounds == initial.sounds,enriched.sounds.first?.id == 30232,
              enriched.duration == 30,enriched.response == initial.response,
              failed.variants == initial.variants else { throw Failure("补查改变原始音频或丢失可用轨道") }
        let start = ProcessInfo.processInfo.systemUptime
        let timeout = try await initial.enriched(at:80) { _ in
            try await Task.sleep(for:.seconds(10))
            return lower
        }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
        guard elapsed >= 1490,elapsed < 4000,timeout.variants == initial.variants else { throw Failure("补查超时未保留首次响应") }
        let discovery = Task {
            try await initial.enriched(at:80) { _ in
                try await Task.sleep(for:.seconds(5))
                return lower
            }
        }
        try await Task.sleep(for:.milliseconds(80))
        discovery.cancel()
        do {
            _ = try await discovery.value
            throw Failure("取消后不应提交旧目录")
        } catch is CancellationError {}
        return "Tiers pid=\(ProcessInfo.processInfo.processIdentifier) async=80 wait=80 variants=\(enriched.variants.count) sound_id=30232 timeout_ms=\(elapsed) preserved=1 cancel=1."
    }
    private func exercisePausedOutput() async throws -> String {
        guard let host = display,host.player === player,host.isReadyForDisplay,
              let main = player.currentItem,let audio = sound.currentItem,!requestedPlay,
              player.rate == 0,sound.rate == 0 else { throw Failure("缺少可暂停的输出") }
        let commands = playCommands
        let before = main.currentTime().seconds
        let beforeAudio = audio.currentTime().seconds
        // Isolate the two samples from the periodic monitor. SwiftUI may
        // restore a nil player on a redraw, so keep the output detached
        // until the second observation and check synchronous ownership.
        monitor?.cancel()
        defer { if player.currentItem === main { watchPlayback(main) } }
        let start = ProcessInfo.processInfo.systemUptime
        host.player = nil
        guard !inspectOutput(main),host.player == nil else { throw Failure("暂停帧恢复未等待输出稳定") }
        try await Task.sleep(for:.milliseconds(Pai.surfaceDelayMS + 60))
        host.player = nil
        guard !inspectOutput(main),host.player === player else { throw Failure("暂停后丢失的输出没有重接") }
        for _ in 0..<55 {
            try await Task.sleep(for:.milliseconds(100))
            if host.isReadyForDisplay { break }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        let after = main.currentTime().seconds
        let afterAudio = audio.currentTime().seconds
        guard host === display,host.player === player,host.isReadyForDisplay,
              player.currentItem === main,sound.currentItem === audio,
              abs(before-after) < 0.1,abs(beforeAudio-afterAudio) < 0.1,
              playCommands == commands,!requestedPlay,player.rate == 0,sound.rate == 0 else {
            throw Failure("重接画面后输出、时钟或暂停意图改变")
        }
        // With the periodic monitor still stopped, inject the lag observed in
        // the mini player. Only pause() can realign it. No play or video seek.
        let target = audioTarget(after)
        guard target > 0.2,pendingSeek == nil,audioSeek == nil else { throw Failure("双轨暂停检查的初始时钟无效") }
        alignAudio(to:target-0.151)
        for _ in 0..<80 {
            if audioSeek == nil { break }
            try await Task.sleep(for:.milliseconds(75))
        }
        let lag = target-audio.currentTime().seconds
        guard audioSeek == nil,(0.13...0.17).contains(lag) else { throw Failure("没有重现暂停时独立音轨落后") }
        pause()
        guard audioSeek != nil else { throw Failure("暂停时没有立即校准音轨") }
        for _ in 0..<80 {
            if audioSeek == nil { break }
            try await Task.sleep(for:.milliseconds(75))
        }
        let residual = abs(audioTarget(main.currentTime().seconds)-audio.currentTime().seconds)
        guard player.currentItem === main,sound.currentItem === audio,
              pendingSeek == nil,audioSeek == nil,abs(after-main.currentTime().seconds) < 0.05,
              residual <= 0.035,playCommands == commands,!requestedPlay,player.rate == 0,sound.rate == 0 else {
            throw Failure("暂停时音轨没有对齐或视频位置改变")
        }
        let correction = "PauseSync lag=\(Int((lag*1000).rounded())) residual=\(Int((residual*1000).rounded())) plays=0."
        return "Output ms=\(Int(elapsed*1000)) play=\(playCommands-commands) v=\(Int(before*1000))/\(Int(after*1000)) a=\(Int(beforeAudio*1000))/\(Int(afterAudio*1000)). \(correction)"
    }
    private func exerciseAudioFormats() async throws -> String {
        let video = SampleTransfer.file(SampleTransfer.video)
        let aac = SampleTransfer.file(SampleTransfer.audio)
        let flac = SampleTransfer.file(SampleTransfer.lossless)
        let muxed = SampleTransfer.file(SampleTransfer.muxed)
        let originalFile = try AVAudioFile(forReading:flac)
        let ordinaryFile = try AVAudioFile(forReading:aac)
        guard originalFile.fileFormat.sampleRate == 96000,ordinaryFile.fileFormat.sampleRate == 48000 else {
            throw Failure("测试音轨采样率不符")
        }
        pause()
        let pair = try Streams(Wire(["dash":["duration":30,
            "video":[["id":16,"baseUrl":SampleTransfer.origin+video.lastPathComponent,"codecs":"avc1"]],
            "audio":[["id":30232,"baseUrl":SampleTransfer.origin+aac.lastPathComponent,"bandwidth":192000]],
            "flac":["audio":["id":30251,"baseUrl":SampleTransfer.origin+flac.lastPathComponent,
                               "backupUrl":[SampleTransfer.origin+"backup/"+flac.lastPathComponent],"codecs":"flac"]]]]))
        streams = pair
        audioRequest = 30251
        speed(1)
        install(track:pair.select(16),streams:pair,jump:2,autoplay:true)
        let picture = player.currentItem
        for (newRate,expected,id) in [(Float(1),flac,30251),(Float(2),aac,30232),(Float(1.5),flac,30251)] {
            let startTime = clock
            speed(newRate)
            func synchronized() -> Bool {
                guard let item = sound.currentItem,let asset = item.asset as? AVURLAsset else { return false }
                return asset.url.lastPathComponent == expected.lastPathComponent && currentAudio?.id == id &&
                    player.currentItem === picture && firstFrame && hasAdvancingTracks &&
                    clock > startTime+0.65 && abs(sound.rate-newRate) < 0.01 &&
                    abs(sound.currentTime().seconds-clock) < 0.32
            }
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(130))
                if error != nil || synchronized() { break }
            }
            guard synchronized(),audioRequest == 30251 else {
                throw Failure("无损与 AAC 切换失败 预期=\(id) 实际=\(currentAudio?.id ?? 0) 倍速=\(newRate)")
            }
        }
        guard audioHosts.count == 2,let failed = sound.currentItem,let picture else {
            throw Failure("无损解码测试缺少备用地址")
        }
        let start = picture.currentTime().seconds
        let decode = NSError(domain:AVFoundationErrorDomain,code:AVError.Code.decodeFailed.rawValue)
        NotificationCenter.default.post(name:AVPlayerItem.failedToPlayToEndTimeNotification,object:failed,
            userInfo:[AVPlayerItemFailedToPlayToEndTimeErrorKey:decode])
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(100))
            if error != nil || (hasAdvancingTracks && currentAudio?.id == 30232 && clock > start+0.65) { break }
        }
        let elapsed = picture.currentTime().seconds-start
        guard hasAdvancingTracks,firstFrame,player.currentItem === picture,sound.currentItem !== failed,
              currentAudio?.id == 30232,audioRequest == 30251,audioRecovery.failed.contains(30251),
              (sound.currentItem?.asset as? AVURLAsset)?.playbackAddress.lastPathComponent == aac.lastPathComponent,
              abs(sound.rate-1.5) < 0.01,elapsed > 0.6,elapsed < 20 else {
            throw Failure("无损解码失败没有保留画面和原音质偏好 \(playbackDiagnostics)")
        }
        pause()
        // The upstream parity sample is a real single-file H.264/AAC asset.
        streams = nil
        videoHosts = [muxed]; audioHosts = []; currentAudio = nil
        speed(1)
        install(video:muxed,audio:nil,jump:0,autoplay:true)
        for _ in 0..<70 {
            try await Task.sleep(for:.milliseconds(80))
            if error != nil || (firstFrame && hasAdvancingTracks && clock >= 0.45) { break }
        }
        guard sound.currentItem == nil,firstFrame,hasAdvancingTracks,clock >= 0.45 else {
            throw Failure("单文件 MP4 未能同时显示画面并启用内嵌音轨")
        }
        pause()
        speed(1.5)
        return "Flac pid=\(ProcessInfo.processInfo.processIdentifier) injected=1 mirrors=2 selected=30251 actual=30232 video=kept advanced=\(Int(elapsed*1000))."
    }
    // Same production start and resolver as ordinary playback. Inject each
    // event before yielding to the resolver. Detect even a transient play()
    // that a later pause would have concealed.
    private func exercisePendingStart(_ item:Media,library:Library) async throws -> String {
        enum Signal:String,CaseIterable { case pause, unplug, interruptedUnplug, denied, expired, early, late }
        func disconnect() {
            NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,
                object:AVAudioSession.sharedInstance(),
                userInfo:[AVAudioSessionRouteChangeReasonKey:NSNumber(value:AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)])
        }
        var results:[String] = []
        for signal in Signal.allCases {
            let before = playCommands
            start(item,library:library,jump:2,continuing:true,forcedPlay:true)
            guard busy,!ready,requestedPlay,let runner = self.runner else { throw Failure("没有进入待起播状态") }
            switch signal {
            case .pause: pause()
            case .unplug: disconnect()
            case .interruptedUnplug:
                interruptionBegan()
                disconnect()
                interruptionEnded(allowed:true)
            case .denied:
                interruptionBegan()
                interruptionEnded(allowed:false)
                interruptionEnded(allowed:true)
            case .expired: countdown = Date.now.addingTimeInterval(-1)
            case .early:
                interruptionBegan()
                interruptionEnded(allowed:true)
            case .late: interruptionBegan()
            }
            await runner.value
            guard ready,offline,error == nil,!busy,source?.key == item.key,
                  let picture = player.currentItem,let audio = sound.currentItem else {
                throw Failure("起播验证未安装双轨 \(signal.rawValue)")
            }
            if signal == .late {
                guard interruption.active,playCommands == before,!requestedPlay,
                      player.rate == 0,sound.rate == 0 else { throw Failure("系统允许之前不应播放") }
                interruptionEnded(allowed:true)
                interruptionEnded(allowed:true)
            }
            let shouldRun = signal == .early || signal == .late
            for _ in 0..<75 {
                try await Task.sleep(for:.milliseconds(100))
                if error != nil { break }
                if shouldRun {
                    if hasAdvancingTracks,clock > 2.5 { break }
                } else if picture.status == .readyToPlay,audio.status == .readyToPlay,pendingSeek == nil {
                    try await Task.sleep(for:.milliseconds(240))
                    break
                }
            }
            let commands = playCommands-before
            guard error == nil,countdown == nil,!interruption.active,requestedPlay == shouldRun,
                  player.currentItem === picture,sound.currentItem === audio,
                  picture.status == .readyToPlay,audio.status == .readyToPlay,
                  commands == (shouldRun ? 1 : 0) else {
                throw Failure("待起播命令错误 \(signal.rawValue) 次数 \(commands) \(playbackDiagnostics)")
            }
            if shouldRun {
                guard hasAdvancingTracks,clock > 2.5 else { throw Failure("中断后双轨未前进 \(signal.rawValue)") }
            } else {
                guard !playing,!buffering,player.rate == 0,sound.rate == 0,pendingSeek == nil,
                      abs(clock-2) < 0.35 else { throw Failure("加载时取消后仍然播放 \(signal.rawValue)") }
            }
            let ms = Int(clock*1000)
            results.append("\(signal.rawValue)=\(commands)@\(ms)")
        }
        return "Startup pid=\(ProcessInfo.processInfo.processIdentifier) " + results.joined(separator:" ") + "."
    }
    var portraitSampleState:String {
        let position = player.currentTime().seconds
        guard firstFrame,hasSeparateAudio,position.isFinite else { return "loading" }
        if hasAdvancingTracks { return "playing" }
        if !requestedPlay,settledPreviewSeek(at:position) { return "paused" }
        return "loading"
    }
    private func portraitSample() async throws -> AVPlayerItem {
        let url = SampleTransfer.file("player_portrait.mp4")
        let asset = AVURLAsset(url:url)
        let sequence = AVMutableComposition()
        guard let input = try await asset.loadTracks(withMediaType:.video).first,
              let output = sequence.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {
            throw Failure("缺少上游竖屏视频")
        }
        let span = try await input.load(.timeRange)
        let rotation = try await input.load(.preferredTransform)
        guard abs(span.duration.seconds - 3) < 0.1,abs(rotation.b) > 0.9 else { throw Failure("竖屏样本方向或时长不符") }
        output.preferredTransform = rotation
        for _ in 0..<10 { try output.insertTimeRange(span,of:input,at:sequence.duration) }
        return AVPlayerItem(asset:sequence)
    }
    func exercisePortrait(inline:CGSize,expanded:CGSize,split:CGSize,
                          resize:(Bool,Bool) -> Void) async throws -> String {
        guard ProcessInfo.processInfo.arguments.contains("--portrait-output") else { throw Failure("需要竖屏模拟器样本") }
        let url = SampleTransfer.file("player_portrait.mp4")
        let audio = SampleTransfer.file(SampleTransfer.audio)
        let main = try await portraitSample()
        source = SampleTransfer.sample
        original = source
        offline = true
        duration = 30
        install(video:url,audio:audio,jump:1,autoplay:false,prepared:main)
        let pid = ProcessInfo.processInfo.processIdentifier
        let work = FileManager.default.temporaryDirectory
        guard let host = display,let viewport = host.parent as? PlayerViewport,let track = sound.currentItem else {
            throw Failure("缺少原始画面输出")
        }
        func capture(_ tag:String) async throws {
            let file = work.appendingPathComponent("portrait-\(tag)-captured.txt")
            PlaybackCheck.report("Visible \(pid)",name:"portrait-\(tag)-ready")
            for _ in 0..<300 {
                if (try? String(contentsOf:file,encoding:.utf8)) == String(pid) { return }
                try await Task.sleep(for:.milliseconds(120))
            }
            throw Failure("竖屏截图未在当前进程完成")
        }
        func measured(_ size:CGSize,full:Bool,running:Bool) async throws -> Int {
            let fit = min(size.width,size.height * 9 / 16)
            for _ in 0..<95 {
                try await Task.sleep(for:.milliseconds(80))
                guard display === host,host.player === player,player.currentItem === main,sound.currentItem === track,
                      playCommands == (running ? 1 : 0) else { throw Failure("视口切换更换了播放器或播放次数异常") }
                let bounds = host.view.bounds.size
                let outer = viewport.view.bounds.size
                let frame = host.videoBounds
                if inFullScreen == full,verticalVideo,host.isReadyForDisplay,host.view.window != nil,
                   abs(outer.width-size.width) < 1,abs(outer.height-size.height) < 1,
                   abs(bounds.width-size.width) < 1,abs(bounds.height-size.height) < 1,
                   abs(frame.width-fit) < 3,abs(frame.height-fit * 16 / 9) < 4,
                   abs(frame.midX-bounds.width/2) < 2,abs(frame.midY-bounds.height/2) < 2,
                   running ? hasAdvancingTracks : settledPreviewSeek(at:1) {
                    return Int(frame.width.rounded())
                }
            }
            throw Failure("竖屏尺寸异常 full=\(full) host=\(viewport.view.bounds) native=\(host.view.bounds) video=\(host.videoBounds) \(playbackDiagnostics)")
        }
        let small = try await measured(inline,full:false,running:false)
        var rows:[String] = []
        for index in 0..<7 {
            let compact = index == 3 || index == 5
            let running = index >= 2
            if index == 2 { play() }
            let before = player.currentTime().seconds
            resize(true,compact)
            let w = try await measured(compact ? split : expanded,full:true,running:running)
            if index == 0 { try await capture("large") }
            if running { try await Task.sleep(for:.milliseconds(220)) }
            resize(false,false)
            let back = try await measured(inline,full:false,running:running)
            if index == 0 { try await capture("inline") }
            let end = player.currentTime().seconds
            let difference = end-before
            guard abs(back-small) <= 1,w > back,abs(clock-end) < 0.8,difference.isFinite,
                  running ? difference > 0.10 : abs(difference) < 0.05 else {
                throw Failure("竖屏进出丢失画面或播放意图 \(index) \(before) \(end)")
            }
            rows.append("\(index)=\(w)/\(back)@\(Int((difference*1000).rounded()))")
        }
        guard playCommands == 1,hasAdvancingTracks else { throw Failure("重复进出后双轨未保持播放") }
        pause()
        return "Portrait passed: pid=\(pid) size=90x160 paused=2 playing=5 plays=1 " + rows.joined(separator:" ")
    }

    func exercisePictureCallbacks(_ library:Library,pop:() -> Void) async throws -> String {
        guard ProcessInfo.processInfo.arguments.contains("--picture-check"),library.account == nil else { throw Failure("访客模拟器检查未启用") }
        for _ in 0..<60 {
            if settledPreviewSeek(at:6),display?.isReadyForDisplay == true { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard offline,let prior = display,let delegate = prior.delegate as? NativePlayer.Coordinator,
              let video = player.currentItem,let audio = sound.currentItem,let first = seat.detail,
              prior.isReadyForDisplay,settledPreviewSeek(at:6),playCommands == 0 else {
            throw Failure("暂停的双轨详情未就绪")
        }
        let before = [video.currentTime().seconds,audio.currentTime().seconds]
        let start = iteration
        var replies:[Bool] = []
        func restore(_ delegate:NativePlayer.Coordinator,_ controller:AVPlayerViewController) {
            delegate.playerViewController(controller,restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:{ replies.append($0) })
        }
        delegate.playerViewControllerWillStartPictureInPicture(prior)
        delegate.playerViewControllerDidStartPictureInPicture(prior)
        restore(delegate,prior)
        guard inPictureInPicture,replies == [true] else { throw Failure("没有复用可见详情") }
        pop()
        for _ in 0..<100 {
            if detachedPicture { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard detachedPicture,library.pictureOwner?.controller === prior else { throw Failure("页面退出时未保留画中画") }
        restore(delegate,prior)
        restore(delegate,prior)
        for _ in 0..<80 {
            if replies.count == 3 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard replies == [true,false,true],let next = display,next !== prior,let second = seat.detail,second != first,
              let current = next.delegate as? NativePlayer.Coordinator,library.resumedVideo?.id == second else {
            throw Failure("重建详情回调异常 \(replies)")
        }
        delegate.playerViewControllerDidStopPictureInPicture(prior)
        guard !inPictureInPicture,library.pictureOwner == nil else { throw Failure("旧画中画仍有持有者") }
        for _ in 0..<80 {
            if next.isReadyForDisplay,next.viewIfLoaded?.window != nil,settledPreviewSeek(at:6) { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        current.playerViewControllerWillStartPictureInPicture(next)
        current.playerViewControllerDidStartPictureInPicture(next)
        delegate.playerViewControllerDidStopPictureInPicture(prior)
        restore(delegate,prior)
        guard iteration == start,inPictureInPicture,library.pictureOwner?.controller === next,
              player.currentItem === video,sound.currentItem === audio,playCommands == 0,
              next.isReadyForDisplay,settledPreviewSeek(at:6),replies == [true,false,true,false] else {
            throw Failure("旧输出干扰了还原后的播放")
        }
        current.playerViewControllerDidStopPictureInPicture(next)
        try await Task.sleep(for:.milliseconds(650))
        let after = [video.currentTime().seconds,audio.currentTime().seconds]
        guard !inPictureInPicture,next.isReadyForDisplay,settledPreviewSeek(at:6),playCommands == 0,
              zip(before,after).allSatisfy({ abs($0.0-$0.1) < 0.05 }) else { throw Failure("还原后没有保留暂停") }
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("picture-captured.txt")
        PlaybackCheck.report("Visible \(pid)",name:"picture-ready")
        for _ in 0..<500 {
            if (try? String(contentsOf:path,encoding:.utf8)) == String(pid) { break }
            try await Task.sleep(for:.milliseconds(120))
        }
        guard (try? String(contentsOf:path,encoding:.utf8)) == String(pid) else {
            throw Failure("等待同进程的画中画还原截图超时")
        }
        guard iteration == start,display === next,next.isReadyForDisplay,next.viewIfLoaded?.window != nil,
              !inPictureInPicture,player.currentItem === video,sound.currentItem === audio,
              settledPreviewSeek(at:6),playCommands == 0 else {
            throw Failure("截图时未保留暂停的双轨详情")
        }
        guard let copy = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }),let soundFile = copy.audio else {
            throw Failure("还原后缺少双轨样本")
        }
        // A different CID starts while the previous system window is active.
        // Delayed callbacks from its old controller must not pause that part.
        var part = copy.item
        part.cid = 2
        let item = SavedVideo(item:part,separateAudio:true,bytes:0)
        let manager = FileManager.default
        guard item.id != copy.id,!manager.fileExists(atPath:item.folder.path),let track = item.audio else { throw Failure("测试缓存冲突") }
        try manager.createDirectory(at:item.folder,withIntermediateDirectories:true)
        let replacement = Transport()
        defer {
            replacement.stop()
            library.stored.removeAll { $0.id == item.id }
            library.removeHistory(item.item)
            try? manager.removeItem(at:item.folder)
        }
        try manager.copyItem(at:copy.video,to:item.video)
        try manager.copyItem(at:soundFile,to:track)
        library.stored.append(item)
        current.playerViewControllerWillStartPictureInPicture(next)
        current.playerViewControllerDidStartPictureInPicture(next)
        guard library.pictureOwner?.controller === next else { throw Failure("旧分 P 未交出播放权") }
        replacement.start(part,library:library,jump:2,forcedPlay:true)
        current.playerViewControllerDidStopPictureInPicture(next)
        restore(current,next)
        for _ in 0..<100 {
            if replacement.hasAdvancingTracks,replacement.clock > 2.8 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard replies == [true,false,true,false,false],player.currentItem == nil,sound.currentItem == nil,
              player.rate == 0,sound.rate == 0,monitor == nil,finishToken == nil,
              library.pictureOwner == nil,library.activeVideo === replacement,replacement.source?.cid == part.cid,
              replacement.hasAdvancingTracks,replacement.clock > 2.8,replacement.playCommands == 1 else {
            throw Failure("迟到的旧分 P 回调影响了新音源 \(replacement.playbackDiagnostics)")
        }
        let times = (before + after).map { String(Int(($0 * 1000).rounded())) }.joined(separator:"/")
        return "Picture passed: callbacks simulated pid=\(pid) replies=10100 clocks=\(times) plays=0 cid=1>2 next=\(Int(replacement.clock*1000)) plays=1 released=1"
    }

    // Inject only the fault. AVPlayerItem, notification routing, the two clocks,
    // CDN selection, manual retry and the saved copy all use the normal transport.
    private func exerciseMediaFaults(_ entry:SavedVideo,library:Library) async throws -> String {
        let videos = ["primary","second","third"].map { SampleTransfer.origin + $0 + "/" + SampleTransfer.video }
        let audio = SampleTransfer.origin + SampleTransfer.audio
        let fixture = try Streams(Wire(["dash":["duration":30,
            "video":[["id":16,"baseUrl":videos[0],"backupUrl":Array(videos.dropFirst()),"codecs":"avc1"]],
            "audio":[["id":30232,"baseUrl":audio,"bandwidth":96000]]]]))
        let track = fixture.select(16)
        guard track.urls.map(\.absoluteString) == videos,library.account == nil,
              library.stored.contains(where:{ $0.id == entry.item.key }) else { throw Failure("超时样本不完整") }
        let routes = Array(track.urls.dropFirst())
        let before = playCommands
        let timeout = PlayerTimeoutRecovery.localSeek
        let urlError = URLError(.timedOut) as NSError
        func notify(_ item:AVPlayerItem,_ issue:NSError) {
            NotificationCenter.default.post(name:AVPlayerItem.failedToPlayToEndTimeNotification,object:item,
                userInfo:[AVPlayerItemFailedToPlayToEndTimeErrorKey:issue])
        }
        func paused(_ at:Double,after old:AVPlayerItem? = nil) async throws {
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(90))
                if error != nil { break }
                if ready,!busy,player.currentItem !== old,firstFrame,!requestedPlay,
                   player.currentItem?.status == .readyToPlay,sound.currentItem?.status == .readyToPlay,
                   settledPreviewSeek(at:at) { return }
            }
            throw Failure("恢复后没有保持双轨暂停 \(at) \(playbackDiagnostics)")
        }
        func load() async throws {
            stop()
            self.library = library
            source = entry.item; original = source; duration = 30
            historyScope = library.historyScope
            streams = fixture
            install(track:track,streams:fixture,jump:7,autoplay:false)
            try await paused(7)
        }
        func stopped(_ main:AVPlayerItem,other:AVPlayerItem) -> Bool {
            !ready && !busy && !requestedPlay && error != nil && failureTokens.isEmpty &&
            finishToken == nil && monitor == nil && refreshWork == nil &&
            player.currentItem === main && sound.currentItem === other && player.rate == 0 && sound.rate == 0
        }
        func exhaust() async throws {
            guard let main = player.currentItem,let other = sound.currentItem else { throw Failure("缺失超时验证轨道") }
            notify(other,timeout)
            for _ in 0..<50 {
                try await Task.sleep(for:.milliseconds(80))
                if error != nil { break }
            }
            guard stopped(main,other:other),timeoutRecovery.retries == 1,error?.contains("手动重试") == true else {
                throw Failure("第二次本地超时没有停止自动重试 \(playbackDiagnostics)")
            }
        }

        for code in [401,412,NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication] {
            try await load()
            guard let main = player.currentItem,let other = sound.currentItem,canTryMP4 else {
                throw Failure("拒绝验证缺少原始线路")
            }
            if code < 0 {
                let wrapped = NSError(domain:NSURLErrorDomain,code:NSURLErrorTimedOut,
                    userInfo:[NSUnderlyingErrorKey:NSError(domain:NSURLErrorDomain,code:code)])
                // One item times out immediately before the other reports
                // the nested challenge. Exercise both arrival orders.
                let audioFirst = code == NSURLErrorUserAuthenticationRequired
                notify(audioFirst ? other : main,urlError)
                notify(audioFirst ? main : other,wrapped)
                for _ in 0..<50 {
                    try await Task.sleep(for:.milliseconds(80))
                    if error != nil { break }
                }
            } else {
                handleFailure(video:true,sound:false,error:code == 401 ? timeout : urlError,status:code)
            }
            notify(other,urlError)
            try await Task.sleep(for:.milliseconds(180))
            guard stopped(main,other:other),errorCode == code,!canTryMP4,videoHosts == track.urls,
                  timeoutRecovery.retries == 0,playCommands == before else {
                throw Failure("拒绝后仍允许被动切线或丢失错误码 \(code) \(playbackDiagnostics)")
            }
        }

        try await load()
        guard let first = player.currentItem else { throw Failure("没有初始视频轨") }
        notify(first,urlError)
        try await paused(7,after:first)
        guard videoHosts == routes,timeoutRecovery.retries == 0,let next = player.currentItem,
              let nextSound = sound.currentItem,currentAudio?.id == 30232 else { throw Failure("URL 超时未仅切换一次线路") }
        let fixedAudio = audioHosts
        notify(next,timeout)
        try await paused(7,after:next)
        notify(nextSound,urlError)
        try await Task.sleep(for:.milliseconds(160))
        guard nextSound !== sound.currentItem,videoHosts == routes,audioHosts == fixedAudio,
              currentVideo == track,currentAudio?.id == 30232,timeoutRecovery.retries == 1,
              settledPreviewSeek(at:7),let prior = player.currentItem else { throw Failure("本地超时替换了线路或改变了暂停意图") }
        let v = Int((player.currentTime().seconds*1000).rounded())
        let a = Int((sound.currentTime().seconds*1000).rounded())
        try await exhaust()
        guard videoHosts == routes,audioHosts == fixedAudio,playCommands == before else { throw Failure("超时耗尽后继续请求") }
        let originalSession = iteration
        retry()
        let newSession = iteration
        retry()
        guard newSession != originalSession,newSession == iteration,let runner else { throw Failure("手动重试会话错误") }
        await runner.value
        notify(prior,timeout)
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(100))
            if error != nil || (hasAdvancingTracks && firstFrame && clock > 7.55) { break }
        }
        guard error == nil,offline,source?.key == entry.item.key,timeoutRecovery.retries == 0,
              playCommands == before + 1,hasAdvancingTracks,firstFrame,clock > 7.55,clock < 20,
              installedPosition == 7 else { throw Failure("手动重试未恢复原分 P 的进度 \(playbackDiagnostics)") }
        let resumed = Int(clock*1000)
        pause()
        seek(9)
        try await paused(9)
        guard let saved = player.currentItem else { throw Failure("手动重试后缺少缓存") }
        // Simulate only a missing audio seek completion and elapsed uptime.
        // The foreground, actual file URLs, two items and recovery are real.
        guard audioSeek == nil,pendingSeek == nil else { throw Failure("音频定位的初始状态错误") }
        audioSeek = UUID()
        let seconds = Double(Pai.stallTimeoutMS)/1000
        for index in 0..<Int(seconds*2) {
            guard !inspectLocalSeek(saved,now:Double(index)/2) else { throw Failure("音频定位过早超时") }
        }
        guard inspectLocalSeek(saved,now:seconds) else { throw Failure("音轨定位未触发恢复") }
        try await paused(9,after:saved)
        try await exhaust()
        guard offlineRetry,offline,videoHosts.isEmpty,audioHosts.isEmpty,localCopy?.id == entry.id,
              playCommands == before + 1 else { throw Failure("本地恢复切到了网络或自动播放") }
        let local = Int((player.currentTime().seconds*1000).rounded())
        // Remove the entry after retry() schedules resolution but before its task runs.
        let originalStore = library.stored
        defer { library.stored = originalStore }
        retry()
        library.stored.removeAll { $0.id == entry.id }
        guard let pending = self.runner else { throw Failure("没有安排离线重试") }
        await pending.value
        guard offline,stage == "offline",error != nil,!busy,!ready,player.currentItem == nil,
              sound.currentItem == nil,playCommands == before + 1 else { throw Failure("缓存移除后离线重试进入了网络分支") }
        stop()
        return "Faults pid=\(ProcessInfo.processInfo.processIdentifier) injected=1 route=3>2>2 retry=1>stop " +
            "paused=\(v)/\(a) denied=401/412/-1013/-1012 paired=2 stale=0 " +
            "manual=\(playCommands-before)@\(resumed) cache=\(local) offlineRetry=1 audioTimeout=1 removed=stop."
    }

    // Key identities are simulated. The seek, frame, speed and episode
    // transitions below run against the actual pair of cached sample tracks.
    private func exerciseKeyInput() async throws -> String {
        let map = PlayerKeyMap()
        let bindings = map.bindings(enabled:true,locked:false,expanded:false,custom:true,exit:false)
        func press(_ key:String,_ shift:Bool = false) throws {
            guard let action = bindings[PlayerKey(key,shift:shift)],applyPlayerKey(action) == nil else {
                throw Failure("无法分发播放快捷键 \(key)")
            }
        }
        func position(_ time:Double) async throws -> Int {
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(90))
                if error != nil { break }
                if firstFrame,settledPreviewSeek(at:time),!requestedPlay {
                    return Int((player.currentTime().seconds*1000).rounded())
                }
            }
            throw Failure("键盘定位未保留双轨暂停 \(time) \(playbackDiagnostics)")
        }
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey:"recentRate")
        let muted = userMuted
        let before = playCommands
        let initialRate = rate
        let initialLevel = volume
        defer {
            setUserMute(muted)
            adjustVolume(initialLevel-volume)
            speed(initialRate)
            if let previous { defaults.set(previous,forKey:"recentRate") }
            else { defaults.removeObject(forKey:"recentRate") }
        }
        guard ownsKeyInput,offline,source?.cid == 1 else { throw Failure("缓存快捷键会话未就绪") }
        try press("space")
        try press("5")
        let a = try await position(15)
        try press("left")
        let b = try await position(10)
        try press("right",true)
        let c = try await position(20)
        try press("j")
        _ = try await position(10)
        try press("m")
        guard player.isMuted == !muted,sound.isMuted == !muted else { throw Failure("静音未覆盖两轨") }
        try press("m")
        try press("down")
        guard volume < initialLevel else { throw Failure("键盘音量没有减小") }
        try press("up")
        try press("2",true)
        guard rate == 2,abs(volume-initialLevel) < 0.001,userMuted == muted,playCommands == before else {
            throw Failure("音量与调速改变了暂停状态")
        }
        let captured = try await currentFrame()
        guard let image = captured.cgImage,image.width == 160,image.height == 90,
              settledPreviewSeek(at:10),playCommands == before else { throw Failure("缓存截图尺寸错误或位置改变") }
        try press("1",true)
        try press("k")
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(100))
            if hasAdvancingTracks,clock > 10.6 { break }
        }
        guard hasAdvancingTracks,clock > 10.6,rate == 1,playCommands == before+1 else { throw Failure("键盘恢复未能同步播放") }
        for (key,cid) in [("]",2),("[",1)] {
            try press(key)
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(100))
                if error != nil || (hasAdvancingTracks && firstFrame && source?.cid == cid && clock > 0.5) { break }
            }
            guard ownsKeyInput,offline,source?.cid == cid,firstFrame,hasAdvancingTracks,clock > 0.5 else {
                throw Failure("快捷键切分 P 失败 \(cid) \(playbackDiagnostics)")
            }
        }
        let token = iteration
        try press("[")
        guard iteration == token,playCommands == before+3 else { throw Failure("首个分 P 不应回绕或跳转队列") }
        return "Keyboard pid=\(ProcessInfo.processInfo.processIdentifier) injected=1 paused=\(a)/\(b)/\(c) " +
            "twoTrackMute=1 volume=1 rate=2>1 frame=\(image.width)x\(image.height) cid=1>2>1 edge=stop plays=\(playCommands-before)."
    }

    private func exerciseCachedParts(_ library:Library,video:URL,audio:URL) async throws -> (sessions:String,faults:String) {
        let manager = FileManager.default
        let bv = "BV" + String(UUID().uuidString.prefix(8)) + "00"
        var created:[SavedVideo] = []
        defer {
            stop()
            library.stored.removeAll { $0.item.bv == bv }
            for entry in created {
                library.removeHistory(entry.item)
                try? manager.removeItem(at:entry.folder)
            }
        }
        for index in 1...2 {
            var part = SampleTransfer.sample
            part.bv = bv; part.cid = index; part.title = "BiliPai · P\(index)"
            let entry = SavedVideo(item:part,separateAudio:true,bytes:0)
            guard !manager.fileExists(atPath:entry.folder.path),let target = entry.audio else { throw Failure("测试缓存目录冲突") }
            try manager.createDirectory(at:entry.folder,withIntermediateDirectories:true)
            created.append(entry)
            try manager.copyItem(at:video,to:entry.video)
            try manager.copyItem(at:audio,to:target)
        }
        library.stored.append(contentsOf:created)
        let faults = try await exerciseMediaFaults(created[0],library:library)
        let starts = try await exercisePendingStart(created[0].item,library:library)
        let keyboard = try await exerciseKeyInput()
        start(created[0].item,library:library,jump:2,continuing:true)
        for cid in [1,2,1] {
            if cid != source?.cid {
                guard let row = episodeGuide.groups.first?.rows.first(where:{ $0.item.cid == cid }) else { throw Failure("未找到测试分 P") }
                // A late seek callback from the old item must not jump the new part to 26s.
                seek(26)
                selectEpisode(row)
            }
            for _ in 0..<80 {
                try await Task.sleep(for:.milliseconds(125))
                if error != nil || (source?.cid == cid && firstFrame && hasAdvancingTracks && clock > 0.45) { break }
            }
            guard source?.cid == cid,source?.bv == bv,offline,firstFrame,hasAdvancingTracks,
                  clock > 0.45,clock < 18,abs(player.rate-1.5) < 0.01 else {
                throw Failure("切换缓存 P\(cid) 时画面、进度或声音错误 frame=\(firstFrame) clock=\(clock)")
            }
        }
        let bluetooth = try await exerciseBluetoothResume()
        let remote = try await exerciseMediaButtons(library)
        return (starts + " " + remote + " " + bluetooth,faults + " " + keyboard)
    }
    // The route event is simulated. Playback, seek, gain and both clocks are real.
    private func exerciseBluetoothResume() async throws -> String {
        let defaults = UserDefaults.standard
        let key = BluetoothPlaybackResume.key
        let saved = defaults.object(forKey:key)
        let base = volume
        defaults.set(true,forKey:key)
        defer {
            cancelBluetoothResume()
            adjustVolume(base-volume)
            if let saved { defaults.set(saved,forKey:key) } else { defaults.removeObject(forKey:key) }
        }
        guard offline,let picture = player.currentItem,let audio = sound.currentItem,
              bluetoothTarget != nil,hasAdvancingTracks else { throw Failure("蓝牙回退缺少缓存双轨") }
        pause()
        seek(10)
        for _ in 0..<80 {
            if settledPreviewSeek(at:10) { break }
            try await Task.sleep(for:.milliseconds(60))
        }
        guard settledPreviewSeek(at:10) else { throw Failure("蓝牙回退样本定位失败") }
        adjustVolume(0.45-volume)
        play()
        for native in [false,true] {
            for _ in 0..<80 {
                if hasAdvancingTracks { break }
                try await Task.sleep(for:.milliseconds(60))
            }
            guard hasAdvancingTracks else { throw Failure("断连前双轨未前进") }
            let before = playCommands
            let revision = seekRevision
            lostAudioOutput(previous:.media,current:.other)
            let paused = clock
            guard bluetoothResume.pending,!requestedPlay,player.rate == 0,sound.rate == 0,
                  player.volume == 0,sound.volume == 0,playCommands == before else {
                throw Failure("断连未同步暂停并保护双轨音量")
            }
            if native { player.playImmediately(atRate:rate) }
            else {
                play()
                guard abs(clock-(paused-2.5)) < 0.05 else { throw Failure("手动续播未回退 2.5 秒") }
            }
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(60))
                if hasAdvancingTracks,!bluetoothResume.pending,bluetoothFadeTask == nil { break }
            }
            guard !bluetoothResume.pending,bluetoothFadeTask == nil,seekRevision == revision &+ 1,
                  hasAdvancingTracks,player.currentItem === picture,sound.currentItem === audio,
                  abs(player.volume-0.45) < 0.001,abs(sound.volume-0.45) < 0.001,
                  playCommands == before + (native ? 0 : 1) else {
                throw Failure("蓝牙续播回退、双轨淡入或播放次数不符 native=\(native) " + playbackDiagnostics)
            }
        }
        return "Bluetooth simulated=1 tracks=2 manual=1 native=1 rewind=2500 fade=320."
    }
    // The simulator cannot press a Bluetooth headset. Drive the same input
    // function used by MPRemoteCommandCenter while both media tracks are real.
    private func exerciseMediaButtons(_ library:Library) async throws -> String {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey:MediaButtonMode.key)
        defer {
            if let old { defaults.set(old,forKey:MediaButtonMode.key) }
            else { defaults.removeObject(forKey:MediaButtonMode.key) }
        }
        let token = iteration
        let before = playCommands
        let pid = ProcessInfo.processInfo.processIdentifier
        func issue(_ event:PlayerRemoteCommand,_ time:Double) -> Bool {
            handleRemote(event,token:token,time:time)
        }
        func paused(at position:Double) async throws -> Int {
            for _ in 0..<80 {
                if settledPreviewSeek(at:position) { break }
                try await Task.sleep(for:.milliseconds(80))
            }
            guard settledPreviewSeek(at:position),!requestedPlay else { throw Failure("媒体键跳转后双轨位置错误") }
            return Int((player.currentTime().seconds * 1000).rounded())
        }
        guard library.remoteOwner === self,source?.cid == 1,commands.count == 9,
              issue(.pause,1),!issue(.toggle,1),!issue(.pause,2),issue(.seek(3),3) else {
            throw Failure("暂停、去重或媒体播放权错误")
        }
        let a = try await paused(at:3)
        defaults.set(MediaButtonMode.seek.rawValue,forKey:MediaButtonMode.key)
        guard issue(.next,4) else { throw Failure("耳机向前 15 秒未响应") }
        let b = try await paused(at:18)
        guard issue(.previous,5) else { throw Failure("耳机向后 15 秒未响应") }
        let c = try await paused(at:3)
        guard issue(.toggle,6),!issue(.play,7) else { throw Failure("重复播放指令未拦截") }
        for _ in 0..<100 {
            if hasAdvancingTracks,clock > 3.65 { break }
            try await Task.sleep(for:.milliseconds(90))
        }
        guard hasAdvancingTracks,clock > 3.65,playCommands == before + 1 else { throw Failure("媒体键未能恢复双轨播放") }
        defaults.set(MediaButtonMode.smart.rawValue,forKey:MediaButtonMode.key)
        guard let host = display,let delegate = host.delegate as? NativePlayer.Coordinator else {
            throw Failure("缺少原始画面输出")
        }
        let oldVideo = player.currentItem
        let originalPlayer = player
        delegate.playerViewControllerWillStartPictureInPicture(host)
        delegate.playerViewControllerDidStartPictureInPicture(host)
        guard inPictureInPicture,issue(.next,8),token != iteration,!issue(.pause,9) else {
            throw Failure("分 P 切换接受了旧会话暂停")
        }
        for _ in 0..<100 {
            if source?.cid == 2,hasAdvancingTracks,clock > 0.45 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard inPictureInPicture,library.pictureOwner?.controller === host,player === originalPlayer,
              player.currentItem !== oldVideo,hasAdvancingTracks else { throw Failure("画中画切集丢失双轨播放器") }
        delegate.playerViewControllerDidStopPictureInPicture(host)
        for _ in 0..<100 {
            if source?.cid == 2,firstFrame,hasAdvancingTracks,clock > 0.75 { break }
            try await Task.sleep(for:.milliseconds(110))
        }
        guard controlsThisSession,commands.count == 9,offline,source?.cid == 2,firstFrame,hasAdvancingTracks,
              clock > 0.75,playCommands == before + 2 else { throw Failure("耳机切集后没有唯一的播放会话") }
        let pos = Int(clock*1000)
        stop()
        guard library.remoteOwner == nil,commands.isEmpty,remoteSession == nil,!issue(.play,10),
              player.currentItem == nil,sound.currentItem == nil else { throw Failure("已停止的媒体会话仍接收指令") }
        return "Remote pid=\(pid) simulated=1 bindings=9 pip=1 paused=\(a)/\(b)/\(c) cid=1>2 next=\(pos) plays=2 stale=0 released=1."
    }
    func beginBranchTest(_ library:Library) throws {
        guard BranchPreview.enabled else { throw Failure("未启用测试") }
        self.library = library
        historyScope = library.historyScope
        owner = library.account?.id
        library.activeVideo = self
        var sample = SampleTransfer.sample
        sample.interactive = true
        source = sample; original = sample; duration = 30
        story = try StoryGraph(version:1).reading(BranchPreview.first(),cid:sample.cid)
        install(video:SampleTransfer.file(SampleTransfer.video),audio:SampleTransfer.file(SampleTransfer.audio),
                jump:0,autoplay:true)
    }
    func playingCachedFiles(_ entry:SavedVideo) -> Bool {
        func matches(_ player:AVPlayer,_ file:URL) -> Bool {
            guard let asset = player.currentItem?.asset as? AVURLAsset, asset.url.isFileURL else { return false }
            return asset.url.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path
        }
        guard offline,source?.key == entry.id,hasAdvancingTracks,matches(player,entry.video) else { return false }
        if let audio = entry.audio { return matches(sound,audio) }
        return sound.currentItem == nil
    }
    func settledPreviewSeek(at target:Double) -> Bool {
        pendingSeek == nil && audioSeek == nil && player.rate == 0 && sound.rate == 0 &&
            abs(player.currentTime().seconds-target) < 0.15 && abs(sound.currentTime().seconds-audioTarget(target)) < 0.2 &&
            abs(clock-target) < 0.15
    }
    var hasAdvancingTracks:Bool {
        guard player.currentItem?.status == .readyToPlay,player.timeControlStatus == .playing,
              let item = player.currentItem,item.presentationSize.width > 0 else { return false }
        guard let audio = sound.currentItem else {
            return item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
        }
        return audio.status == .readyToPlay && sound.rate > 0 && sound.timeControlStatus == .playing &&
            audioSeek == nil && audio.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio } &&
            abs(audio.currentTime().seconds - item.currentTime().seconds) < 0.65
    }
    var playbackDiagnostics:String {
        let videoError = (player.currentItem?.error as NSError?)?.code ?? 0
        let audioError = (sound.currentItem?.error as NSError?)?.code ?? 0
        let status = " wants=\(requestedPlay) vStatus=\(player.currentItem?.status.rawValue ?? -1) aStatus=\(sound.currentItem?.status.rawValue ?? -1)"
        let playback = " vRate=\(player.rate) aRate=\(sound.rate) state=\(player.timeControlStatus.rawValue) ready=\(ready)"
        let videoClock = player.currentTime().seconds
        let audioClock = sound.currentTime().seconds
        let skew = sound.currentItem == nil ? "single" : String(format:"%.3f",videoClock-audioClock)
        let timing = " aState=\(sound.timeControlStatus.rawValue) skew=\(skew) seeking=\(pendingSeek != nil) audioSeeking=\(audioSeek != nil) locked=\(heldRate.locked) rate=\(rate)"
        return "stage=\(stage) api=\(errorCode) video=\(videoError) audio=\(audioError) separate=\(sound.currentItem != nil) quality=\(quality) duration=\(Int(duration)) clock=\(Int(clock))" + status + playback + timing
    }
}
#endif


// NearbyPlaybackBridge.resolvePlayerForMedia. Read only the active transport,
// including its private generation and intent, before a handoff or late ACK.
extension Transport {
    func nearbyBinding(for app:Library) -> NearbyPlayback.Binding? {
        guard library === app,ownsMute(app),let scope = historyScope,
              scope.accepts(app.historyScope,loggedIn:app.account?.id),let source,
              ready,!busy,error == nil,!offline,!interacting,!controlsLocked,dragPreview == nil,
              !inPictureInPicture,!requestingPicture,!usingProjection,!player.isExternalPlaybackActive,
              !dlna.active,!dlna.busy,castAttempt == nil,!checkingMP4,
              !storySwitching,story == nil,storyPrompt == nil,source.interactive != true,
              source.episodeRestriction == nil,!interruption.active,audioHandoff == nil,
              !bluetoothResume.pending,!sleepDeadlinePassed,!heldRate.pressing,
              !changingLanguage,!awaitingSound,qualitySwitch.pending == nil,audioSwitch.pending == nil,
              !seekWaiting,pendingSeek == nil,audioSeek == nil,partPhase.mayChangeTracks,
              let item = player.currentItem,item.status == .readyToPlay,
              item.error == nil,player.error == nil,rate.isFinite,rate > 0 else { return nil }
        // A native pause or rate command can arrive before the next tick.
        let active = player.timeControlStatus != .paused
        guard requestedPlay == active,active || player.rate == 0,
              player.rate == 0 || abs(player.rate-rate) < 0.01 else { return nil }
        return .init(scope:scope,iteration:iteration,pair:failurePair,route:outputRevision,
                     player:ObjectIdentifier(player),item:ObjectIdentifier(item),
                     audio:sound.currentItem.map { ObjectIdentifier($0) },key:source.key,
                     seek:seekRevision,intent:castReturnIntent,command:inlineCommand,
                     playing:active,rate:rate,audioOnly:audioOnly,portrait:portraitPager,
                     seat:seat,watchLater:watchLater,quality:live ? liveQuality : quality,
                     completion:nearbyVideoOrder?.shuffled == true ? -1 : playbackCompletion.rawValue,
                     listenMode:audioOnly ? app.listenOrder.mode.rawValue : "",
                     shuffled:audioOnly && app.listenOrder.shuffled)
    }
}


// NearbyHandoffHost. The receive token also exists before AVFoundation
// has installed an item, when nearbyBinding(for:) correctly returns nil.
extension Transport {
    var nearbyReceiveToken:NearbyReceive.Token {
        .init(iteration:iteration,intent:castReturnIntent,seek:seekRevision,rate:rate)
    }
    var nearbyReceiverFree:Bool {
        !interruption.active && displacedIntent == nil && audioHandoff == nil && !bluetoothResume.pending &&
        !interacting && !heldRate.pressing && !controlsLocked && dragPreview == nil && !checkingMP4 &&
        !inPictureInPicture && !requestingPicture && !usingProjection && !player.isExternalPlaybackActive &&
        !dlna.active && !dlna.busy && castAttempt == nil && !storySwitching && storyPrompt == nil &&
        partPhase.mayChangeTracks && !changingLanguage && qualitySwitch.pending == nil && audioSwitch.pending == nil
    }
    var nearbyOutputAttached:Bool {
        if audioOnly { return true }
        guard let display,display.player === player,let view = display.viewIfLoaded,
              view.window?.windowScene?.activationState == .foregroundActive,!view.isHidden,
              view.bounds.width > 1,view.bounds.height > 1 else { return false }
        return true
    }
    var nearbyOutputPlaying:Bool {
        guard nearbyOutputAttached,ready,!busy,!buffering,!awaitingSound,!missingVideoSound,
              pendingSeek == nil,audioSeek == nil,requestedPlay,let main = player.currentItem,
              main.status == .readyToPlay,player.timeControlStatus == .playing,
              abs(player.rate-rate) < 0.01 else { return false }
        if !audioOnly {
            guard display?.isReadyForDisplay == true,main.presentationSize.width > 0,
                  main.presentationSize.height > 0,live || firstFrame else { return false }
        }
        if let audio = sound.currentItem {
            guard audio.status == .readyToPlay,sound.timeControlStatus == .playing,sound.rate > 0,
                  abs(audio.currentTime().seconds-audioTarget(main.currentTime().seconds)) < 0.65 else { return false }
        }
        let track = sound.currentItem ?? main
        return track.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
    }
    func commitNearbyPlayback(_ video:NearbyPolicy.Video,expected:NearbyPlayback.Binding,app:Library) -> Bool {
        guard nearbyReceiverFree,nearbyOutputAttached,nearbyBinding(for:app) == expected,
              !expected.playing,live == (video.mediaType == "live") else { return false }
        if !live {
            let seconds = Double(video.positionMs) / 1000
            guard duration <= 0 || seconds < duration else { return false }
            // Synchronize this session, without recording a manual speed
            // preference. The regular seek path aligns a separate DASH track.
            selectRate(video.speed,store:false)
            movePlayhead(seconds,automatic:false)
        }
        startPlaying(restartAtEnd:false)
        return tapPlaybackIntent
    }
}
