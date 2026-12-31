// GPL-3.0 · VideoPlaybackViewModel.switchPage and VideoDetailSessionPolicy.
// A tap reserves the target CID. The active detail remains committed until
// both tracks have prerolled at the selected position for this visit.
import Foundation

enum VideoPartSwitchPolicy {
    // A request still belongs to the old CID during loading. The new
    // CID owns AVKit during opening, but may still need its previous pair.
    enum Phase:Equatable,Sendable {
        case idle,loading,opening
        init(pending:Bool,opening:Bool) {
            self = pending ? .loading : opening ? .opening : .idle
        }
        // Discarding the previous pair (route change, seek, timeout) does
        // not confirm the new one. An explicitly missing audio selection
        // still needs a way out before any frame can be delivered.
        init(pending:Bool,awaitingOutput:Bool,needsSound:Bool) {
            self.init(pending:pending,opening:awaitingOutput && !needsSound)
        }
        var mayChangeTracks:Bool { self == .idle }
        var message:String? {
            switch self {
            case .loading:return "正在载入分 P，请稍后再切换音画或线路"
            case .opening:return "正在确认新分 P 的画面和声音，请稍候"
            case .idle:return nil
            }
        }
    }
    struct Origin:Sendable,Equatable {
        let scope:HistoryScope
        let visit,pair:UUID
        let detail:UUID?
        let bv:String
        let cid:Int
        let seek:UInt
    }
    // Once the failed return has replaced the player, neither part owns a
    // usable AVPlayerItem. Retain the two distinct actions, never their URLs.
    struct Interrupted:Equatable,Sendable {
        let id = UUID()
        let scope:HistoryScope
        let visit:UUID
        let bv:String
        let previous,requested:Part
        let jump:Int?
        var previousTitle:String { "P" + String(previous.number) }
        var requestedTitle:String {
            "P" + String(requested.number) + (jump.map { " · " + Format.clock($0) } ?? "")
        }
        init?(scope:HistoryScope,visit:UUID,bv:String,prior:Int,target:Int,jump:Int?,parts:[Part]) {
            guard bv.hasPrefix("BV"),prior > 0,target > 0,prior != target,
                  let old = parts.first(where:{ $0.id == prior }),let next = parts.first(where:{ $0.id == target }),
                  old.number > 0,next.number > 0,old.number != next.number,
                  parts.filter({ $0.id == prior || $0.number == old.number }).count == 1,
                  parts.filter({ $0.id == target || $0.number == next.number }).count == 1,
                  VideoPartSwitchPolicy.fits(jump,duration:Double(next.duration)) else { return nil }
            self.scope = scope
            self.visit = visit
            self.bv = bv
            self.previous = old
            self.requested = next
            self.jump = jump
        }
        func accepts(scope:HistoryScope,visit:UUID,item:Media,parts:[Part],issue:PlaybackLoadIssue?) -> Bool {
            switch issue {
            case nil,.network,.timeout,.emptyStream,.service,.unknown:break
            default:return false
            }
            guard self.scope == scope,self.visit == visit,item.bv == bv,item.cid == previous.id,
                  item.kind == .video,item.episode == 0,item.interactive != true,item.episodeRestriction == nil,
                  let latest = Self(scope:scope,visit:visit,bv:bv,prior:previous.id,target:requested.id,
                                    jump:jump,parts:parts) else { return false }
            return latest.previous == previous && latest.requested == requested
        }
        func renewing(visit:UUID) -> Self? {
            Self(scope:scope,visit:visit,bv:bv,prior:previous.id,target:requested.id,
                 jump:jump,parts:[previous,requested])
        }
    }
    // Keep only the failed intent, never an address or a prepared player.
    // Re-selecting a note timestamp must not turn into a history resume.
    struct Retry:Identifiable,Sendable,Equatable {
        let id = UUID()
        let origin:Origin
        let target,number:Int
        let jump:Int?
        let afterOpening:Bool
        var preparation:UUID? = nil
        var title:String {
            let page = "P\(number)"
            return jump.map { page + " · " + Format.clock($0) } ?? page
        }
        func accepts(_ current:Origin?,parts:[Part]) -> Bool {
            guard current == origin,target > 0,target != origin.cid,number > 0,
                  let page = parts.first(where:{ $0.id == target }),page.number == number,
                  parts.filter({ $0.id == target }).count == 1 else { return false }
            guard let jump else { return true }
            return jump >= 0 && (page.duration <= 0 || jump < page.duration)
        }
    }
    // Page duration is sometimes absent from the detail but available
    // on the media response. Both players must use the same restart rule.
    static func startPosition(jump:Int?,local:Int,remote:Int?,duration:Double) -> Int {
        if let jump { return max(0,jump) }
        return PlayerRestart.position(Double(max(0,remote ?? local)),duration:duration) ?? 0
    }
    // An explicit timestamp must still exist in the newly issued playurl.
    // Unknown length is common before preroll and cannot disprove a jump.
    static func fits(_ jump:Int?,duration:Double) -> Bool {
        guard let jump else { return true }
        return jump >= 0 && duration.isFinite && duration >= 0 && (duration == 0 || Double(jump) < duration)
    }
    // VideoPlaybackViewModel.recoverPlaybackSource. The old item's error
    // may belong to a pair that will be replaced by the selected part.
    struct Outgoing:Equatable,Sendable {
        let scope:HistoryScope
        let visit,pair:UUID
        let bv:String
        let cid:Int
        init(_ origin:Origin) {
            scope = origin.scope; visit = origin.visit; pair = origin.pair
            bv = origin.bv; cid = origin.cid
        }
        enum Action:Equatable { case discard,wait,recover,stop }
        func action(scope:HistoryScope?,visit:UUID,pair:UUID,bv:String?,cid:Int?,
                    pending:Bool,denied:Bool) -> Action {
            guard self.visit == visit,self.pair == pair,self.bv == bv,self.cid == cid else { return .discard }
            guard self.scope == scope,!denied else { return .stop }
            return pending ? .wait : .recover
        }
    }
    // VideoPlaybackViewModel caps an initial load at 15 seconds. Keep
    // that same budget across a path transition, independently of media
    // preroll. Retry the read only after a real loss/change of connectivity.
    struct Lookup:Sendable {
        let began:TimeInterval
        private(set) var retried = false
        init(began:TimeInterval) { self.began = began }
        func remainingMS(at now:TimeInterval) -> Int? {
            let elapsed = now - began
            guard elapsed.isFinite,elapsed >= 0,elapsed < 15 else { return nil }
            return max(1,Int(((15 - elapsed)*1000).rounded(.down)))
        }
        mutating func retry(_ error:NSError,changed:Bool,now:TimeInterval) -> Bool {
            guard !retried,remainingMS(at:now) != nil,error.domain == NSURLErrorDomain,
                  SourceRecovery.classify(status:0,error:error) == .network else { return false }
            switch error.code {
            case NSURLErrorNetworkConnectionLost,NSURLErrorNotConnectedToInternet:break
            case NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed,NSURLErrorTimedOut:
                guard changed else { return false }
            default:return false
            }
            retried = true
            return true
        }
    }
    struct Path:Sendable {
        enum Action:Equatable { case wait,prepare,restart,expired }
        let began:TimeInterval
        private(set) var last:PlaybackQualityMode.Connection?
        private(set) var queriedSaver = false
        init(began:TimeInterval) { self.began = began }
        mutating func update(_ next:PlaybackQualityMode.Connection?,now:TimeInterval,
                             samePath:Bool = true) -> Action {
            let elapsed = now - began
            guard elapsed.isFinite,elapsed >= 0,elapsed < 10 else { return .expired }
            guard let next else { last = nil; return .wait }
            defer { last = next }
            // NWPath can change even when both routes are unmetered Wi-Fi.
            // A previously prepared pair must not cross that change.
            return samePath && last == next ? .prepare : .restart
        }
        // A DASH selector may return its lowest tier even if that tier
        // exceeds a newly active data saver. Stop before fetching media.
        static func allows(_ quality:Int,dash:Bool,policy:PlaybackQualityMode) -> Bool {
            guard dash,policy.saving else { return true }
            return quality > 0 && quality <= min(32,policy.request)
        }
        // Returning is another media request. Apply the same saver rule as
        // AdaptiveVideoPolicy.Part, including its explicit manual override.
        static func allowsReturn(_ quality:Int,dash:Bool,mode:AdaptiveVideoPolicy.Mode,
                                 network:PlaybackQualityMode.Connection?,saver:PlaybackQualityMode.Saver) -> Bool {
            guard let network else { return false }
            let policy = PlaybackQualityMode(preferred:quality,automatic:false,
                saving:mode.locked == nil && network.saving(saver),continuingPart:true)
            return allows(quality,dash:dash,policy:policy)
        }
        mutating func needsSaver(initial:Int,policy:PlaybackQualityMode,tiers:[Int]) -> Bool {
            guard !queriedSaver,initial > 32,policy.saving,policy.request <= 32,
                  !tiers.contains(where:{ $0 > 0 && $0 <= policy.request }) else { return false }
            queriedSaver = true
            return true
        }
    }
    // Mirror pendingPageSwitchCid without publishing the incoming CID as
    // the active page. Even two taps on the same part get different IDs
    // when the first one has been cancelled.
    struct Progress:Identifiable,Sendable,Equatable {
        enum Stage:String,Sendable {
            case path = "正在连接网络"
            case manifest = "正在获取播放地址"
            case reconnect = "正在重新连接"
            case history = "正在读取续播位置"
            case offline = "等待网络恢复"
            case saver = "正在获取省流画质"
            case renew = "正在刷新过期地址"
            case picture = "正在准备画面"
            case audio = "正在准备声音"
            case pair = "正在准备音视频"
            case route = "正在切换线路"
            case handoff = "正在确认播放位置"

            static func preroll(picture:Bool,separate:Bool,audio:Bool) -> Self {
                if separate && !audio { return picture ? .audio : .pair }
                return picture ? .handoff : .picture
            }
        }
        let id:UUID
        let number:Int
        let stage:Stage
        var title:String { "P\(number) · " + stage.rawValue }
    }
    struct Selection:Sendable,Equatable {
        let id = UUID()
        let origin:Origin
        let cid:Int
        var play:Bool
        let command:UInt
        let initiallyRunning:Bool
        var jump:Int?
        var backward = false
        var completedAt:UInt?
        var stage:Progress.Stage = .path

        func canCancel(_ token:UUID?,at current:Origin?) -> Bool {
            token == id && current == origin
        }
        func current(_ selection:Self?,at current:Origin?) -> Bool {
            selection?.id == id && current == origin
        }
        // The outgoing player is stopped internally on completion. Keep a
        // later Play or Pause and never restart that finished CID while the
        // incoming pair is still being prepared.
        mutating func didEnd(before:UInt,after:UInt,running:Bool) {
            if (completedAt ?? command) != before { play = running }
            completedAt = after
        }
        mutating func resumeAfterEnd(command:UInt) -> Bool {
            guard completedAt != nil else { return false }
            play = true
            completedAt = command
            return true
        }
        func autoplay(command:UInt,running:Bool) -> Bool {
            // A natural end is not a user pause. A subsequent explicit
            // command still owns the intent, including Play followed by Pause.
            if let completedAt,completedAt == command { return play }
            if self.command != command || running != initiallyRunning { return running }
            return play
        }
    }
    // Same cancellation policy as PlaybackRequest.retryAfterScopeChange,
    // scoped to this single switchPage call and its original lookup clock.
    struct Refresh {
        let target:Int
        let deadline:Lookup
        private var change:PlaybackStart.ScopeRefresh
        init(_ selection:Selection,began:TimeInterval) {
            target = selection.cid
            deadline = .init(began:began)
            change = .init(request:selection.id,scope:selection.origin.scope)
        }
        mutating func consume(_ selection:Selection?,origin:Origin?,scope:HistoryScope,user:Int?,
                              previous:Int,current:Int?,now:TimeInterval) -> Bool {
            guard let selection,selection.cid == target,selection.origin == origin,
                  deadline.remainingMS(at:now) != nil else { return false }
            return change.consume(request:selection.id,scope:scope,user:user,loading:true,
                                  previous:previous,current:current)
        }
    }
    // VideoPlaybackPolicies.buildPlaybackCdnFallbackState / mediaFileKey.
    // Scope this ledger to one target CID. Keep the original signed URLs in
    // Streams, and retire the failed file on its own track only.
    struct Routes {
        private(set) var attempted = MissingMediaFiles()
        private(set) var renewed = false
        init(item:String,session:UUID) {
            attempted.begin(part:item,session:session)
        }
        func candidates(_ urls:[URL],audio:Bool,now:TimeInterval) -> [URL] {
            attempted.remaining(urls,audio:audio).filter { PlaybackCDN.allowed($0,now:now) }
        }
        mutating func retire(_ url:URL,audio:Bool) {
            attempted.stalled(url,audio:audio)
        }
        // A refreshed DASH response for the same CID may still advertise
        // the voice but omit its audio list. It cannot replace a known pair.
        static func keepsSound(required:Bool,dash:Bool,hasSounds:Bool) -> Bool {
            !required || !dash || hasSounds
        }
        // Distinguish a genuine deadline from a forbidden host, malformed
        // signature, or a server refusing an otherwise current request.
        mutating func renewIfExpired(_ urls:[URL],now:TimeInterval) -> Bool {
            guard !renewed,now.isFinite,now > 0,
                  let ms = Int64(exactly:(now * 1000).rounded(.down)),
                  urls.contains(where:{ PlaybackCDN.allowed($0,now:0) &&
                      SourceRecovery.expired(status:403,video:$0,audio:nil,nowMS:ms) })
            else { return false }
            renewed = true
            return true
        }
        static func shouldReplace(start:TimeInterval,now:TimeInterval,ready:Bool,failed:Bool,
                                  hasBackup:Bool) -> Bool {
            if failed { return true }
            guard !ready,hasBackup,now.isFinite,start.isFinite,start >= 0 else { return false }
            return (now-start)*1000 >= Double(Pai.startTimeoutMS)
        }
        // Match a 403 to the track that actually returned it. Expiry
        // of the companion URL cannot authorize another request for it.
        static func refusal(status:Int,error:NSError?,url:URL?,now:TimeInterval) -> Int? {
            let reason = SourceRecovery.resolve(status:status,error:error)
            if reason.fault == .denied { return reason.code }
            if [-101,-351,-352,-403,-412].contains(status) { return status }
            guard status == 403 else { return nil }
            guard let url,PlaybackCDN.allowed(url,now:0),now.isFinite,now > 0,
                  let ms = Int64(exactly:(now*1000).rounded(.down)),
                  SourceRecovery.expired(status:status,video:url,audio:nil,nowMS:ms) else { return status }
            return nil
        }
        static func canRetry(status:Int,error:NSError?,decoder:Bool,stalled:Bool) -> Bool {
            let fault = SourceRecovery.classify(status:status,error:error)
            guard !decoder,fault != .denied,status != 403,status != -101,
                  status != -351,status != -352,status != -403,status != -412 else { return false }
            // Unknown decoder, DRM or local file errors are not CDN errors.
            return fault == .network || (stalled && status == 0 && error == nil)
        }
    }

    // A manually selected part can be prepared at a fixed destination.
    // Expiry belongs to the tap, not the latest route or rate revision.
    struct Preroll:Equatable,Sendable {
        let picture:URL
        let audio:URL?
        let position:Int
        let offset:Int
        let speed:Float
        let output:UUID
        // Error logs and playbackRevision cross suspension points.
        // Retiring a mirror is allowed only for the preparation observed
        // before the reads. The old player remains audible during this time.
        func acceptsReport(pathUnchanged:Bool,sameSelection:Bool,output:UUID,speed:Float,offset:Int) -> Bool {
            pathUnchanged && sameSelection && self.output == output &&
                self.speed == speed && (audio == nil || self.offset == offset)
        }
        func keepsPicture(_ other:Self) -> Bool {
            picture == other.picture && position == other.position &&
                speed == other.speed && output == other.output
        }
        func keepsSound(_ other:Self) -> Bool {
            audio != nil && audio == other.audio && position == other.position &&
                offset == other.offset && speed == other.speed && output == other.output
        }
        enum Step:Equatable { case wait,ready,failed,expired }
        func step(elapsed:TimeInterval,videoReady:Bool,audioReady:Bool,failed:Bool) -> Step {
            guard elapsed.isFinite,elapsed >= 0,elapsed < 10 else { return .expired }
            guard !failed,position >= 0,speed.isFinite,speed > 0 else { return .failed }
            return videoReady && (audio == nil || audioReady) ? .ready : .wait
        }
        // A loaded range alone may refer to the wrong kind of track.
        // Do not detach the previous player until the required media
        // types are enabled and positioned at their own target times.
        static func usableTrack(enabled:Bool,at position:Double,target:Double) -> Bool {
            enabled && position.isFinite && target.isFinite && target >= 0 &&
                position >= 0 && abs(position-target) <= 0.35
        }
        func reusable(video:URL,sound:URL?,at:Int,speed:Float,now:TimeInterval) -> Bool {
            picture == video && audio == sound && position == at && self.speed == speed && active(at:now)
        }
        func canCommit(output:UUID,speed:Float,offset:Int,now:TimeInterval) -> Bool {
            self.output == output && self.speed == speed && (audio == nil || self.offset == offset) && active(at:now)
        }
        private func active(at now:TimeInterval) -> Bool {
            guard PlaybackCDN.allowed(picture,now:now) else { return false }
            return audio.map { PlaybackCDN.allowed($0,now:now) } ?? true
        }
    }
    // Bound to the new pair only after AVKit has taken both items. An old
    // callback must never navigate back into a different visit or output.
    struct Opening:Equatable,Sendable {
        let scope:HistoryScope
        let visit,pair,response,output:UUID
        let detail:UUID?
        let bv:String
        let cid:Int
        let seek:UInt
        let began:TimeInterval

        func accepts(scope:HistoryScope?,visit:UUID,pair:UUID,response:UUID?,output:UUID,detail:UUID?,
                     bv:String?,cid:Int?,seek:UInt,now:TimeInterval) -> Bool {
            let elapsed = now - began
            return elapsed.isFinite && elapsed >= 0 && elapsed < 30 && self.scope == scope &&
                self.visit == visit && self.pair == pair && self.response == response &&
                self.output == output && self.detail == detail && self.bv == bv &&
                self.cid == cid && self.seek == seek
        }
        static func confirmed(frame:Bool,seeking:Bool,playing:Bool,requiresSound:Bool,
                              soundReady:Bool,soundPlaying:Bool,soundDelta:Double,
                              mainPlaying:Bool = true) -> Bool {
            guard frame,!seeking,!playing || mainPlaying else { return false }
            guard requiresSound else { return true }
            // A paused DASH companion needn't start, but it must be at
            // the requested offset before the switch can drop its fallback.
            guard soundReady,SoundSync.aligned(soundDelta) else { return false }
            return !playing || soundPlaying
        }
        static func permitsReturn(videoStatus:Int,audioStatus:Int) -> Bool {
            // A 403 is also used for expired media. Let the ordinary renewal
            // path decide. Do not re-open an older signed URL in either case.
            for code in [videoStatus,audioStatus] {
                if [401,403,412,429,451,-101,-351,-352,-403,-412].contains(code) { return false }
            }
            return true
        }
        static func permitsReturn(picture:MissingMediaFiles.Report,sound:MissingMediaFiles.Report,
                                  videoURL:URL?,audioURL:URL?,now:TimeInterval) -> Bool {
            // A generic 403 still belongs to the regular error handler.
            // Both tracks need independent evidence of an expired deadline.
            let v = picture.expiredMedia(videoURL,at:now) ? 0 : picture.code
            let a = sound.expiredMedia(audioURL,at:now) ? 0 : sound.code
            return permitsReturn(videoStatus:v,audioStatus:a)
        }
    }
    enum Action:Equatable { case unavailable,keep,cancel,prepare }
    static func action(_ target:Int,for origin:Origin,known:Bool,pending:Selection?,
                       jump:Int? = nil,forced:Bool? = nil) -> Action {
        guard known,target > 0,origin.cid > 0,origin.bv.hasPrefix("BV") else { return .unavailable }
        if target == origin.cid { return pending == nil ? .keep : .cancel }
        if let pending,pending.origin == origin,pending.cid == target {
            // A remote Next is an explicit zero, while a row tap can use
            // saved history. Only coalesce requests with the same intent.
            if jump == pending.jump,forced == nil || forced == pending.play { return .keep }
        }
        return .prepare
    }
}
