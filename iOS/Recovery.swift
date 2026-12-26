// GPL-3.0 · VideoPlaybackPolicies, VideoPlaybackViewModel and PlayerErrorRecoveryPolicy
import Foundation

// The video and audio players have independent loading clocks. The player
// supplies uptime instead of wall time, and only counts contiguous buffer.
struct StallWatch {
    private var since:TimeInterval?
    private var started = false
    mutating func interrupt() { since = nil }
    mutating func check(now:TimeInterval,waiting:Bool,wantsPlay:Bool,advanced:Bool,
                        forward:Double,hasAlternative:Bool) -> Bool {
        if advanced { started = true }
        guard waiting,wantsPlay,hasAlternative,now.isFinite,forward.isFinite,forward >= 0 else {
            since = nil
            return false
        }
        guard let began = since,now >= began else { since = now; return false }
        let timeout = Double(started ? Pai.stallTimeoutMS : Pai.startTimeoutMS)
        guard (now-began)*1000 >= timeout else { return false }
        let limit = started ? 0.0 : Double(Pai.startupBufferMS)
        guard forward*1000 <= limit else { return false }
        since = nil
        return true
    }
}

// VideoPlaybackPolicies.mediaFileKey and VideoPlaybackViewModel.missingMediaFiles.
// DASH audio and video have independent mirror lists on iOS. A failing
// audio file must not evict the healthy picture on the very same host.
struct MissingMediaFiles {
    private var part:String?
    private var session:UUID?
    private var missing = Set<String>()

    mutating func begin(part:String,session:UUID) {
        if self.part != part || self.session != session { missing.removeAll() }
        self.part = part
        self.session = session
    }

    private static func key(_ url:URL) -> String? {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let scheme = parts.scheme?.lowercased(),scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(),!host.isEmpty,
              parts.user == nil,parts.password == nil,!parts.percentEncodedPath.isEmpty else { return nil }
        return host + parts.percentEncodedPath
    }

    struct Report:Sendable {
        let code:Int
        fileprivate let file:String?
        init(code:Int,uri:String?) {
            self.code = code
            if code == 403 || code == 404 || code == 567,
               let uri,let url = URL(string:uri) {
                file = MissingMediaFiles.key(url)
            } else { file = nil }
        }
    }

    // An error without a matching request URI could concern a redirected
    // resource or a different track. Keep its status for normal recovery.
    mutating func record(main:Report?,separate:Report?,video:URL?,audio:URL?,listen:Bool) {
        let primary = listen ? (audio ?? video) : video
        if let file = main?.file,primary.flatMap(Self.key) == file { missing.insert(file) }
        if !listen,let file = separate?.file,audio.flatMap(Self.key) == file { missing.insert(file) }
    }

    // Within a retry chain never loop through freshly signed aliases.
    func alternatives(_ urls:[URL]) -> [URL] {
        guard !missing.isEmpty else { return urls }
        return urls.filter { url in
            guard let file = Self.key(url) else { return true }
            return !missing.contains(file)
        }
    }

    // A fresh playurl may have no other mirror. Preserve the original order
    // in that case and let SourceRecovery enforce its normal attempt limit.
    func preferred(_ urls:[URL]) -> [URL] {
        let candidates = alternatives(urls)
        return candidates.isEmpty ? urls : candidates
    }
}

struct SourceRecovery {
    enum Action:Equatable { case refresh,lower(Int),stop }
    enum Fault:Equatable { case network,denied,other }
    private var refreshed = false
    private var reduced = false

    // Only media I/O failures may initiate a new playurl request. Authentication
    // and interactive verification are user actions.
    static let causeLimit = 8
    static func classify(status:Int,error:NSError?) -> Fault {
        resolve(status:status,error:error).fault
    }

    // An AVFoundation wrapper, a 5xx entry or a timeout on the other track
    // must not obscure an authentication challenge. Keep the real error code.
    static func resolve(status:Int,error:NSError?) -> (fault:Fault,code:Int) {
        if [401,412,429,451].contains(status) { return (.denied,status) }
        var network = (400...599).contains(status)
        var cause = error
        for _ in 0..<causeLimit {
            guard let current = cause else { break }
            if current.domain == NSURLErrorDomain {
                if [NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication].contains(current.code) {
                    return (.denied,current.code)
                }
                if [NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                    NSURLErrorNetworkConnectionLost,NSURLErrorDNSLookupFailed,NSURLErrorBadServerResponse,
                    NSURLErrorNotConnectedToInternet,NSURLErrorResourceUnavailable,NSURLErrorFileDoesNotExist].contains(current.code) {
                    network = true
                }
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return (network ? .network : .other,status)
    }
    mutating func next(_ fault:Fault,quality:Int,choices:[Int],audioOnly:Bool) -> Action {
        guard fault == .network else { return .stop }
        if !refreshed { refreshed = true; return .refresh }
        if !audioOnly,!reduced,let lower = choices.filter({ $0 > 0 && $0 < quality }).max() {
            reduced = true
            return .lower(lower)
        }
        return .stop
    }
}

// AVPlayer may still report .playing when the timeline is frozen. Bound that
// wait even after the last URL, using the same startup/stall limits as BiliPai.
struct PlaybackDeadline {
    private var last:Double?
    private var since:TimeInterval?
    private var started = false
    mutating func interrupt() { last = nil; since = nil }
    // A synchronization seek changes the timestamp without rendering any audio.
    // Discard its baseline, but keep counting time towards recovery.
    mutating func repositioned() { last = nil }
    mutating func expired(now:TimeInterval,time:Double,wantsPlay:Bool,rendering:Bool = true) -> Bool {
        guard wantsPlay,now.isFinite else { interrupt(); return false }
        if !rendering { repositioned() }
        let position = rendering && time.isFinite && time >= 0 ? time : nil
        if let old = last,let position,position - old > 0.025 {
            started = true
            since = now
            last = position
            return false
        }
        if last == nil || (position ?? 0) < (last ?? 0) { last = position }
        guard let since,now >= since else { self.since = now; return false }
        // Allow a second window for seek/preroll before renewing the final source.
        let limit = Double(started ? Pai.stallTimeoutMS : Pai.startTimeoutMS) * 2 / 1000
        guard now-since >= limit else { return false }
        interrupt()
        return true
    }
}

// Work through the ordinary audio candidates exposed by AudioStreamSelectionPolicy.
// Leave the saved preference intact and never promote a track to Dolby or Hi-Res.
struct AudioRecovery {
    // PremiumAudioPlaybackFailurePolicy: changing mirrors cannot repair an
    // unsupported decoder. A video renderer failure must not demote the audio.
    static func skipMirrors(selected:Streams.Sound?,video:Bool,sound:Bool,listen:Bool,
                            decoder:Bool,fault:SourceRecovery.Fault) -> Bool {
        guard selected?.kind == .lossless,decoder,fault == .other else { return false }
        return listen ? video : sound && !video
    }

    private(set) var failed = Set<Int>()
    private var tried = Set<URL>()
    mutating func next(after current:Streams.Sound,options:[Streams.Sound]) -> Streams.Sound? {
        failed.insert(current.id)
        tried.formUnion(current.track.urls)
        return options.first { $0.kind == .standard && !failed.contains($0.id) &&
            tried.isDisjoint(with:$0.track.urls) }
    }
}

enum SoundSync {
    // An immediate seek to a moving clock is already late by the time audio
    // renders. Project the calibrated media time to the next host-clock anchor.
    static let lead = 0.12
    static func anchor(video:Double,rate:Float,offset:Int,duration:Double) -> Double? {
        guard video.isFinite,video >= 0,rate.isFinite,(0.1...8).contains(rate),
              duration.isFinite,duration > 0 else { return nil }
        let projected = video + lead * Double(rate)
        let target = SoundCalibration.position(projected,offset:offset,duration:duration)
        guard projected < duration,target > 0,target < duration else { return nil }
        return target
    }
    private static let resumeTolerance = 0.035
    // Use the same calibrated position for pause and resume. A short drift
    // acceptable during playback must not be carried into the next host.
    static func alignOnPause(target:Double,audio:Double,seeking:Bool) -> Bool {
        !seeking && target.isFinite && audio.isFinite && target >= 0 && audio >= 0 &&
            abs(target-audio) > resumeTolerance
    }
    // Restart in the same turn when both paused clocks are already aligned.
    // A pending seek, route delay or unready track belongs to the normal sync loop.
    static func canResume(video:Double,audio:Double,offset:Int,rate:Float,seeking:Bool) -> Bool {
        guard !seeking,rate.isFinite,rate > 0,video.isFinite,audio.isFinite,video >= 0,audio >= 0,
              video > 0 || offset <= 0 else { return false }
        return abs(video-audio) <= resumeTolerance
    }
    static func correct(video:Double,sound:Double,playing:Bool,rate:Float,elapsed:TimeInterval) -> Bool {
        guard video.isFinite,sound.isFinite,video >= 0,sound >= 0 else { return false }
        let skew = abs(video-sound)
        if skew > max(0.7,0.4 * Double(rate)) { return elapsed >= 0.22 }
        if !playing { return skew > 0.09 && elapsed >= 0.3 }
        return skew > 0.16 && elapsed >= 1
    }
}

// VideoRepository.fetchAsGuestFallback only requests public HTML5 MP4.
// Never use this route for an entitlement, account or verification failure.
enum CompatiblePlayback {
    static func allowed(_ item:Media,code:Int,offline:Bool) -> Bool {
        !offline && item.kind == .video && item.episode == 0 && item.interactive != true &&
            item.bv.hasPrefix("BV") && item.cid > 0 &&
            ![NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication,401,403,412,429,451,-101,-102,-104,-352,-403,-412,-404,-10403].contains(code)
    }
    static func fields(_ item:Media,quality:Int) throws -> [String:String] {
        guard allowed(item,code:0,offline:false) else { throw Failure("此内容不支持兼容播放") }
        let qn = [80,64,32,16].first { $0 <= quality } ?? 16
        return ["bvid":item.bv,"cid":String(item.cid),"qn":String(qn),"fnval":"1","fnver":"0",
                "fourk":"1","platform":"html5","high_quality":qn >= 64 ? "1" : "0"]
    }
    static func read(_ data:Wire) throws -> Streams {
        try Streams.requireAccess(data)
        guard data["durl"].list.count == 1,let raw = data["durl"].list.first,
              let route = try? Projection(data),let url = route.urls.first else {
            throw Failure("没有可用的单文件 MP4，请使用原线路")
        }
        let segment:[String:Any] = ["url":url.absoluteString,"backup_url":route.urls.dropFirst().map(\.absoluteString),
                                    "id":route.quality,"length":raw["length"].int]
        return try Streams(Wire(["durl":[segment]]))
    }
}

// BluetoothAudioExperiencePolicy schedules the picture relative to the sound.
// On iOS the video clock stays primary, so apply the inverse to a separate audio track.
enum SoundCalibration {
    static func normalize(_ value:Int) -> Int {
        Int((Double(min(300,max(-300,value)))/25).rounded())*25
    }
    static func position(_ clock:Double,offset:Int,duration:Double) -> Double {
        guard clock.isFinite else { return 0 }
        let adjusted = max(0,clock-Double(normalize(offset))/1000)
        return duration.isFinite && duration > 0 ? min(adjusted,duration) : adjusted
    }
    static func label(_ value:Int) -> String {
        let n = normalize(value)
        guard n != 0 else { return "默认同步" }
        return n < 0 ? "画面延后 \(-n) ms" : "画面提前 \(n) ms"
    }
    static func delta(video:Double,audio:Double) -> Int? {
        guard video.isFinite,audio.isFinite,video >= 0,audio >= 0,abs(audio-video) < 86400 else { return nil }
        return Int(((audio-video)*1000).rounded())
    }
}

// VideoPlaybackPolicies.resolvePageSwitchStartPositionMs. An explicit retry
// can resume the in-memory position without storing it in watch history.
enum PlayerRestart {
    static func sample(_ value:Double,playable:Bool,seeking:Bool) -> Double? {
        guard playable,!seeking,value.isFinite,value >= 0,value < Double(Int.max) else { return nil }
        return value
    }
    static func position(_ clock:Double,duration:Double) -> Int? {
        guard clock.isFinite,clock >= 1,clock < Double(Int.max) else { return nil }
        if duration.isFinite && duration > 0 && clock >= max(0,duration-5) { return 0 }
        return Int(clock)
    }
    static func part(_ selected:Media,confirmed:Bool) -> Int? {
        guard confirmed,selected.kind == .video,selected.interactive != true,selected.episode == 0,selected.cid > 0 else { return nil }
        return selected.cid
    }
}

// An audio AVPlayer can report .playing for a file with only video. The mute
// and volume controls are deliberately not used as track availability signals.
struct AudioTrackWatch {
    private var since:TimeInterval?
    mutating func missing(now:TimeInterval,expected:Bool,ready:Bool,selected:Bool) -> Bool {
        guard expected,ready,!selected,now.isFinite else { since = nil; return false }
        guard let start = since,now >= start else { since = now; return false }
        return (now-start)*1000 >= Double(Pai.frameTimeoutMS)
    }
}

// VideoPlaybackUseCase and PlayerLifecyclePlaybackPolicy. Only seed intent
// once per new item. A completed request must not restore its initial value.
enum PlaybackStart {
    static func requested(forced:Bool?,live:Bool,continuing:Bool,audio:Bool,autoplay:Bool) -> Bool {
        forced ?? (live || continuing || audio || autoplay)
    }

    enum Resume { case cancel, pending, play }
    static func resume(allowed:Bool,valid:Bool,ready:Bool,waiting:Bool) -> Resume {
        guard allowed,valid else { return .cancel }
        if ready { return .play }
        return waiting ? .pending : .cancel
    }
}

// PlayerLifecyclePlaybackPolicy. An interruption may end after a remote pause,
// output disconnect, expired sleep timer or navigation to another video.
struct PlaybackInterruption {
    private(set) var active = false
    private var previousIntent = false
    mutating func begin(playing:Bool,requested:Bool) {
        guard !active else { return }
        previousIntent = playing || requested
        active = true
    }
    mutating func cancelResume() { previousIntent = false }
    mutating func end(allowed:Bool) -> Bool {
        defer { self = PlaybackInterruption() }
        return active && previousIntent && allowed
    }
}
