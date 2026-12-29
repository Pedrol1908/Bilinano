// GPL-3.0 · AdaptiveDashTrackPolicy and VideoPlaybackUseCase. AVPlayer
// reopens individual video representations, so changes must be infrequent.
import Foundation

struct AdaptiveVideoPolicy:Sendable {
    // VideoLoadPolicy.resolveHdrAutoUpgradeCandidates. This is a one-shot
    // promotion after an SDR start, independent of the same-range ABR ladder.
    enum PremiumStart {
        static func eligible(initial:Bool,mode:PlaybackQualityMode,vip:Bool,hdAccess:Bool,
                             link:PlaybackQualityMode.Connection,quality:Int,selected:Bool) -> Bool {
            initial && mode.automatic && !mode.continuingPart && !mode.saving && vip && hdAccess &&
                link.canReusePreheat && (1..<125).contains(quality) && !selected
        }
        static func candidates(advertised:Set<Int>,hdr:Bool,dolby:Bool) -> [Int] {
            var values:[Int] = []
            if hdr && advertised.contains(129) { values.append(129) }
            if dolby && (advertised.contains(126) || !hdr) { values.append(126) }
            if hdr { values.append(125) }
            return values
        }
        static func withinWindow(start:TimeInterval,now:TimeInterval) -> Bool {
            let elapsed = now - start
            return elapsed.isFinite && elapsed >= 0 && elapsed < 30
        }
    }
    // Adaptive DASH can change video while using the same representation
    // for sound. Keep only already accepted, still authorized audio routes.
    // In particular, do not restore a mirror retired during audio recovery.
    static func retainedSound(previous:Streams.Sound?,selected:Streams.Sound?,installed:URL?,
                              active:[URL],eligible:[URL],now:TimeInterval) -> [URL]? {
        guard let previous,previous == selected,let installed,installed == active.first,
              previous.track.urls.contains(installed),eligible.contains(installed),
              PlaybackCDN.allowed(installed,now:now) else { return nil }
        return active.filter { eligible.contains($0) && previous.track.urls.contains($0) &&
            PlaybackCDN.allowed($0,now:now) }
    }
    // The visible player keeps its own clock during preparation. A native
    // AVKit scrub may not issue a Transport seek, so also bound clock drift.
    struct Upgrade:Sendable {
        enum Action:Equatable { case wait,take,discard,failed }
        let start:Double
        let time:TimeInterval
        let rate:Float
        let explicit:Bool
        init?(position:Double,time:TimeInterval,rate:Float,buffer:Double,explicit:Bool) {
            guard position.isFinite,position >= 0,time.isFinite,time >= 0,
                  rate.isFinite,(0.1...3).contains(rate),buffer.isFinite,
                  buffer >= 4 * Double(rate) else { return nil }
            start = position
            self.time = time
            self.rate = rate
            self.explicit = explicit
        }
        func action(now:TimeInterval,position:Double,ready:Bool,failed:Bool) -> Action {
            let elapsed = now - time
            guard elapsed.isFinite,elapsed >= 0,elapsed <= 2.5,position.isFinite,position >= 0,
                  abs(position - (start + elapsed * Double(rate))) < 0.55 else { return .discard }
            if failed { return .failed }
            if ready { return .take }
            // A manual selection can proceed through ordinary installation.
            // An unready automatic upgrade must never stall the old stream.
            if elapsed >= 1.5 { return explicit ? .take : .discard }
            return .wait
        }
    }

    // AVPlayer changes item identity before it presents the replacement.
    // A menu opened on the previous item may still be on screen. Accept
    // its explicit quality tap only for this one pending automatic move.
    struct Transition:Sendable {
        enum Manual:Equatable { case adopt,restore,replace }
        let iteration,response,change,fromPair,toPair,route:UUID
        let media:String
        let scope:HistoryScope
        let previous,target:Int
        func manual(_ requested:Int,menu:UUID,pair:UUID,route:UUID,iteration:UUID,response:UUID,
                    change:UUID,media:String,scope:HistoryScope) -> Manual? {
            guard requested > 0,previous > 0,target > 0,fromPair != toPair,
                  pair == toPair,route == self.route,menu == fromPair || menu == toPair,
                  iteration == self.iteration,response == self.response,
                  change == self.change,media == self.media,scope == self.scope else { return nil }
            if requested == target { return .adopt }
            return requested == previous ? .restore : .replace
        }
        static func position(visible:Double?,requested:Double,original:Double) -> Double? {
            let candidates:[Double?] = [visible,requested,original]
            for case let value? in candidates {
                if value.isFinite && value >= 0 && value < Double(Int.max) { return value }
            }
            return nil
        }
    }
    // The same representation can be returned with another CDN URL, a
    // different signature or an updated deadline. Only manual selection
    // may retry it in this source and language after a failed transition.
    struct Rejections:Sendable {
        private struct Key:Hashable,Sendable {
            let quality,bandwidth,codecID:Int
            let codec:String
            init(_ track:Streams.Track) {
                quality = track.id
                bandwidth = track.bandwidth
                codecID = track.codecID
                codec = VideoCodec.family(track.codec)?.rawValue ?? track.codec.lowercased()
            }
        }
        private var failed = Set<Key>()
        var isEmpty:Bool { failed.isEmpty }
        mutating func reject(_ track:Streams.Track) { failed.insert(Key(track)) }
        func contains(_ track:Streams.Track) -> Bool { failed.contains(Key(track)) }
    }
    // VideoPlaybackViewModel.playbackRecoveryGeneration. Reading an access
    // log suspends even when a manual command keeps the same AVPlayerItem.
    struct Selection:Sendable {
        private(set) var revision = UUID()
        mutating func changed() { revision = UUID() }
        func permitsRetry(observed:UUID,failed:Bool) -> Bool {
            failed || revision == observed
        }
    }

    // A fresh language, output or signed manifest may still have the same
    // BV, CID and quality. Only the network's learned preferences carry over.
    struct WeakRoute:Equatable,Sendable {
        let scope:WeakPlayback.Scope
        let account:HistoryScope
        let pair,response,output:UUID
        let language:String
        let audioRequest:Int
        let audioID:Int?
        let mode:Mode

        // Use the very same concrete representation as changeQuality.
        // An advertised-only tier or failed decoder is not a fallback.
        static func choices(_ streams:Streams,current:Int,codecs:VideoCodecSession,
                            rejected:Rejections?) -> [Int] {
            streams.choices.compactMap { option in
                guard option.id < current,let track = codecs.exact(streams,option.id),
                      rejected?.contains(track) != true else { return nil }
                return track.id
            }
        }
    }
    // A stream id is reused across parts and dubs. Keep the context of
    // the presented options, including menus opened before the first sound.
    struct TrackMenu:Equatable,Sendable {
        let visit,response,pair,output:UUID
        let media:String
        let listening:Bool
        let request:Int
        let speed:Float
        let awaitingSound:Bool
        let route:PlayerRouteAudioPolicy

        func matches(_ current:Self?,device:PlayerRouteAudioPolicy) -> Bool {
            self == current && route == device
        }
    }
    // AudioQualitySelectionMenu checks the active representation, while
    // the requested preference controls whether another tap is meaningful.
    struct AudioMenuRow:Identifiable,Equatable,Sendable {
        let id:Int
        let title:String
        let selected,enabled:Bool
        let summary:String
        init(option:Streams.Sound?,title:String,requested:Int,current:Int?) {
            let value = option?.id ?? Pai.autoAudio
            id = value
            self.title = title
            selected = value == current
            // Leave the preferred track actionable if no sound is installed.
            // A premium-only response can need a manual switch back to 1x.
            enabled = value != requested || current == nil
            var parts:[String] = []
            if requested != current {
                if value == requested { parts.append("已选偏好") }
                else if selected { parts.append("当前音轨") }
            }
            if let codec = option?.track.codec,!codec.isEmpty,codec.utf8.count <= 48,
               codec.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) ||
                   $0 == 46 || $0 == 45 || $0 == 95 }) { parts.append(codec) }
            summary = parts.joined(separator:" · ")
        }
    }
    // BottomControlBar.TRANSLATION. The empty language is an explicit
    // return to the original voice, including while a request is running.
    struct VoiceOptions:Equatable,Sendable {
        let menu:VoiceMenu
        let choices:[Translation]
        let current:String
        let requested:String?
        let title:String
        let cancelTitle:String?
        init?(menu:VoiceMenu,current:String,requested:String?,languages:[Translation],
              stage:String?,confirming:Bool) {
            guard !languages.isEmpty || !current.isEmpty || requested != nil else { return nil }
            self.menu = menu
            self.current = current
            self.requested = requested
            choices = [Translation(id:"",name:"原声")] + languages
            func label(_ code:String) -> String {
                if code.isEmpty { return "原声" }
                return languages.first { $0.id == code }?.name ?? code
            }
            if let requested,menu.pending != nil,!confirming {
                let target = label(requested)
                title = (stage ?? "正在切换配音") + " · " + target
                cancelTitle = "取消切换至" + target
            } else {
                title = (confirming ? "正在确认配音和画面" : "AI 配音") + " · " + label(current)
                cancelTitle = nil
            }
        }
    }
    // Language menus can outlive the AVKit item that presented them.
    struct VoiceMenu:Equatable,Sendable {
        let visit,response,pair,output:UUID
        let pending:UUID?
        enum Tap:Equatable { case cancel,load,ignore }
        func tap(_ value:String,selected:String,requested:String?,available:[Translation]) -> Tap {
            if value == selected { return pending == nil ? .ignore : .cancel }
            guard value != requested,value.isEmpty || available.contains(where:{ $0.id == value }) else { return .ignore }
            return .load
        }
    }

    // VideoRepository.getInitialPlayback and PlaybackQualityDiscovery. A
    // language is part of the request identity, including supplementary tiers
    // and the single refresh allowed when the media deadline passes.
    struct VoiceDirectory:Sendable {
        let streams:Streams
        let backgroundTier:Int?

        static func target(mode:Mode,current:Int,saving:Bool) -> Int {
            let target = mode.request(current:current,saving:saving)
            return saving && mode.locked == nil ? min(32,target) : target
        }
        static func fields(for media:Media,quality:Int,language:String) -> [String:String]? {
            guard media.episode == 0,media.episodeRestriction == nil,media.cid > 0,
                  media.bv.hasPrefix("BV"),quality > 0,language.isEmpty || Translation.valid(language) else { return nil }
            var result = ["bvid":media.bv,"cid":String(media.cid),"qn":String(quality),
                          "fnver":"0","fnval":"4048","fourk":"1","voice_balance":"1"]
            if !language.isEmpty { result["cur_language"] = language }
            return result
        }
        static func matches(_ data:Wire,item:Media,language:String) -> Bool {
            for payload in [data,data["video_info"]] where payload.exists {
                if payload["cid"].exists,payload["cid"].int != item.cid { return false }
                if payload["bvid"].exists,payload["bvid"].text != item.bv { return false }
                if payload["cur_language"].exists,payload["cur_language"].text.trimmed != language { return false }
            }
            return true
        }
        // The previous language might have had no Hi-Res track. Reapply
        // the actual output policy unless the viewer pinned this device.
        static func audioRequest(_ current:Int,session:PlayerRouteAudioPolicy.Session,
                                 enabled:Bool,streams:Streams) -> Int {
            guard session.manual != session.route,let base = session.preferred else { return current }
            return session.route.choose(base,enabled:enabled,available:Set(streams.sounds.map(\.id)),
                                        ordinary:streams.ordinary != nil)
        }
    }

    // Keep the selected order from routeOrder. Only URLs returned for the
    // new representation can become the installed primary or its backups.
    struct VoiceRoutes:Equatable,Sendable {
        let video,audio:[URL]
        enum Decision:Equatable { case prepare(VoiceRoutes),expired,unavailable,unchanged }
        static func resolve(video:[URL],audio:[URL],previous:Set<URL>,now:TimeInterval) -> Decision {
            guard now.isFinite,now > 0 else { return .unavailable }
            let picture = video.filter { PlaybackCDN.allowed($0,now:now) }
            let sound = audio.filter { PlaybackCDN.allowed($0,now:now) }
            guard previous.isDisjoint(with:sound) else { return .unchanged }
            if !picture.isEmpty && !sound.isEmpty { return .prepare(.init(video:picture,audio:sound)) }
            // Only a valid, positive deadline can make a URL allowed at
            // time zero but ineligible now. A malformed URL or a missing
            // track must not cause another request.
            guard !picture.isEmpty || video.contains(where:{ PlaybackCDN.allowed($0,now:0) }),
                  !sound.isEmpty || audio.contains(where:{ PlaybackCDN.allowed($0,now:0) }) else {
                return .unavailable
            }
            return .expired
        }
    }

    // requestQuality pins the advertised tier on the displayed part. A
    // cancellation from an old menu must not cancel a later tap on the
    // same tier, even when the display still owns the original pair.
    struct TierRead:Equatable,Sendable,Identifiable {
        enum Stage:String,Sendable {
            case requesting = "获取中"
            case offline = "等待网络"
            case reconnecting = "重新获取"
            case positioning = "等待定位"
            case preparing = "准备中"
        }
        let id = UUID()
        let pair,response:UUID
        let quality:Int
        var stage:Stage = .requesting
        func owns(_ token:UUID,pair:UUID?,response:UUID?) -> Bool {
            token == id && pair == self.pair && response == self.response
        }
        // requestQuality keeps the chosen tier until the actual handoff.
        // A pending seek, including an audio-only correction, must finish
        // before sampling the new position. Paused playback is valid.
        static func positioning(dragging:Bool,preview:Bool,video:Bool,audio:Bool) -> Bool {
            dragging || preview || video || audio
        }
        enum Handoff:Equatable { case keepPreparing,wait(Stage),installCurrent,expired }
        // A speculative decoder is tied to the clock and path it buffered.
        // Discard that decoder after a discontinuity, not the manual choice.
        static func handoff(start:TimeInterval,now:TimeInterval,invalidated:Bool,
                            online:Bool,positioning:Bool) -> Handoff {
            guard VoicePreparation.withinBudget(start:start,now:now) else { return .expired }
            guard online else { return .wait(.offline) }
            guard !positioning else { return .wait(.positioning) }
            return invalidated ? .installCurrent : .keepPreparing
        }
    }
    // Both per-language and exact-quality reads keep the previous pair
    // playing. A received result starts the shorter preparation timer.
    typealias VoiceLookup = TrackLookup
    struct TrackLookup:Sendable {
        typealias Link = PlaybackQualityMode.Connection
        enum Step:Equatable { case wait,load,prepare,expired,unstable }
        private var lookup:VideoPartSwitchPolicy.Lookup
        private var issued:Link?
        private var tier:Int?
        private var disconnected = false
        private var changed = false
        private var preparedAt:TimeInterval?
        init(began:TimeInterval) { lookup = .init(began:began) }
        func remaining(at now:TimeInterval) -> Int? {
            guard let limit = lookup.remainingMS(at:now) else { return nil }
            guard let start = preparedAt else { return limit }
            guard VoicePreparation.withinBudget(start:start,now:now) else { return nil }
            return min(limit,max(1,Int(((8-(now-start))*1000).rounded(.down))))
        }
        mutating func received(at now:TimeInterval) {
            if preparedAt == nil { preparedAt = now }
        }
        mutating func step(_ link:Link?,target:Int,now:TimeInterval) -> Step {
            guard remaining(at:now) != nil else { return .expired }
            guard let link else {
                if issued != nil { disconnected = true }
                return .wait
            }
            if issued == nil {
                issued = link
                tier = target
                return .load
            }
            if !disconnected,link == issued,target == tier { return .prepare }
            guard !changed else { return .unstable }
            changed = true
            disconnected = false
            issued = link
            tier = target
            return .load
        }
        mutating func retry(_ error:NSError,on link:Link?,now:TimeInterval) -> Bool {
            guard !changed,remaining(at:now) != nil,issued != nil,
                  lookup.retry(error,changed:link != issued,now:now) else { return false }
            // Spend the same reconnect allowance as a successful manifest
            // whose path became stale. Refusals and cancellation never retry.
            disconnected = true
            return true
        }
        func permitsInstall(_ link:Link?,target:Int,now:TimeInterval) -> Bool {
            link != nil && issued == link && tier == target && !disconnected &&
                preparedAt != nil && remaining(at:now) != nil
        }
    }

    struct VoicePreparation:Sendable {
        let start:TimeInterval
        let position:Double
        let speed:Float
        let seek:UInt
        let offset:Int
        // A jump in AVKit need not increment our own seek counter. Re-anchor
        // after a discontinuity, while allowing pause and normal forward play.
        func stale(at now:TimeInterval,position:Double,speed:Float,seek:UInt,offset:Int) -> Bool {
            let elapsed = now - start
            return !elapsed.isFinite || elapsed < 0 || !position.isFinite || position < 0 ||
                self.speed != speed || self.seek != seek || self.offset != offset ||
                position < self.position - 0.5 ||
                position > self.position + elapsed * Double(speed) + 0.75
        }
        static func withinBudget(start:TimeInterval,now:TimeInterval) -> Bool {
            let elapsed = now - start
            return elapsed.isFinite && elapsed >= 0 && elapsed < 8
        }
    }

    // A different language may supply a new manifest. Even identical codec
    // metadata is insufficient if the new response no longer lists this URL.
    static func retainedPicture(previous:Streams.Track?,selected:Streams.Track,installed:URL?,
                                active:[URL],eligible:[URL],now:TimeInterval) -> [URL]? {
        guard let previous,let installed,installed == active.first,
              previous.id == selected.id,previous.codecID == selected.codecID,
              previous.codec == selected.codec,previous.bandwidth == selected.bandwidth,
              previous.dashByteRanges == selected.dashByteRanges,
              previous.urls.contains(installed),selected.urls.contains(installed),
              eligible.contains(installed),PlaybackCDN.allowed(installed,now:now) else { return nil }
        return active.filter { previous.urls.contains($0) && selected.urls.contains($0) &&
            eligible.contains($0) && PlaybackCDN.allowed($0,now:now) }
    }
    struct MissingVoice:LocalizedError {
        var errorDescription:String? { "没有取得所选配音，原音轨已保留" }
    }
    // A representation is a transient result. Do not confuse the bitrate
    // we switched to under load with a tier explicitly picked by the user.
    enum Mode:Equatable,Sendable {
        case preset
        case manual(Int)
        case automatic(cap:Int,explicit:Bool)
        var locked:Int? {
            if case .manual(let id) = self { return id }
            return nil
        }
        var cap:Int? {
            if case .automatic(let value,_) = self,value > 0 { return value }
            return nil
        }
        func active(automatic:Bool,segments:Bool) -> Self {
            if case .automatic(_,let explicit) = self,!explicit && !(automatic && segments) { return .preset }
            return self
        }
        func request(current:Int,saving:Bool) -> Int {
            if let locked { return locked }
            let actual = current > 0 ? current : 80
            guard let cap else { return actual }
            return min(actual,saving ? min(32,cap) : cap)
        }
        func replacing(_ streams:Streams,current:Int,saving:Bool,codecs:VideoCodecSession,
                       rejected:Rejections = .init()) -> Streams.Track? {
            let target = request(current:current,saving:saving)
            if locked != nil { return codecs.exact(streams,target) }
            guard cap != nil,streams.isDash else { return codecs.select(streams,target) }
            let supported = streams.choices.compactMap { codecs.exact(streams,$0.id) }
            // Keep the presently visible tier on language changes, even if
            // the session may subsequently step back up to its original cap.
            let limit = saving ? min(32,cap ?? target) : cap ?? target
            let compatible = supported.filter {
                $0.id <= limit && AdaptiveVideoPolicy.sameRange(current,$0.id) && !rejected.contains($0)
            }
            return compatible.first { $0.id <= target } ?? compatible.last
        }
    }
    struct Part:Sendable {
        let request:PlaybackQualityMode
        let mode:Mode
        let language:String
        func effectiveRequest(saving:Bool) -> PlaybackQualityMode {
            // Only a deliberate manual lock overrides the data saver. A
            // preset has no adaptive ladder to lower it after the handoff.
            guard saving,mode.locked == nil else { return request }
            return PlaybackQualityMode(preferred:request.preferred,automatic:false,saving:true,continuingPart:true)
        }
    }
    static func part(from source:Media,to target:Media,cid:Int,known:Bool,current:Int,
                     pendingPrevious:Int?,mode:Mode,language:String,
                     pendingVoice:(quality:Int,language:String)? = nil) -> Part? {
        // A dub may replace both DASH tracks. Until its first synchronized
        // output, the language and quality come from the same prior pair.
        let selected = pendingVoice?.language ?? language
        guard let part = PlaybackQualityMode.part(from:source,to:target,cid:cid,known:known,
            current:current,pendingPrevious:pendingVoice?.quality ?? pendingPrevious) else { return nil }
        return Part(request:part,mode:mode,language:Translation.valid(selected) ? selected : "")
    }
    private static func sameRange(_ a:Int,_ b:Int) -> Bool {
        // HDR, Dolby Vision and HDR Vivid are distinct output modes. Keep
        // each isolated, including when both representations decode as HEVC.
        guard Pai.quality[a] != nil,Pai.quality[b] != nil else { return false }
        if a == b { return true }
        let special = [125,126,129]
        return !special.contains(a) && !special.contains(b)
    }
    static func ladder(_ streams:Streams,current:Streams.Track,codecs:VideoCodecSession,
                       cap:Int) -> [Streams.Track] {
        guard streams.isDash,cap >= 0,cap == 0 || current.id <= cap,
              current.hasDashByteRanges,current.bandwidth > 0,streams.variants.contains(current),
              let family = VideoCodec.family(current.codec),!codecs.failed.contains(family) else { return [] }
        // Let the session choose its preferred family for each quality, the
        // same as a manual switch. Keep the other bitrates of that family.
        var allowed = Set<Int>()
        for row in streams.choices where cap == 0 || row.id <= cap {
            guard sameRange(row.id,current.id),let track = codecs.exact(streams,row.id),
                  VideoCodec.family(track.codec) == family else { continue }
            allowed.insert(row.id)
        }
        guard allowed.contains(current.id) else { return [] }
        var candidates = [current.bandwidth:current]
        for row in streams.variants where allowed.contains(row.id) && VideoCodec.family(row.codec) == family {
            // Incomplete segment metadata in the selected set falls back to
            // the original fixed stream. The caller gates the active audio.
            guard row.hasDashByteRanges else { return [] }
            guard row.bandwidth > 0,row.bandwidth != current.bandwidth,
                  candidates[row.bandwidth] == nil else { continue }
            candidates[row.bandwidth] = row
        }
        guard candidates.count > 1 else { return [] }
        return candidates.values.sorted { $0.bandwidth < $1.bandwidth }
    }

    // Decisions below are iOS-specific. Wall-clock runway is different
    // from buffered media time at non-unit playback speeds.
    private struct Evidence:Sendable {
        var start:Double?
        var samples = 0
        mutating func sustained(_ observed:Bool,now:Double,seconds:Double,minimum:Int) -> Bool {
            guard observed else { self = Self(); return false }
            if start == nil { start = now }
            samples = min(100,samples + 1)
            return samples >= minimum && now - (start ?? now) >= seconds
        }
    }
    private var samples:[Streams.Track] = []
    private var source:Streams.Track?
    private var lastTime:Double?
    private var lastRate:Double = 0
    private var decision:Double?
    private var stalled = Evidence()
    private var slow = Evidence()
    private var fast = Evidence()

    // A pause, seek, route change or new AVPlayerItem invalidates samples
    // but must not erase the cooldown of an already requested change.
    mutating func interrupt() {
        clearEvidence()
        lastTime = nil
    }
    private mutating func clearEvidence() {
        stalled = Evidence()
        slow = Evidence()
        fast = Evidence()
    }

    // A data-saver cap is a limit, not a measurement of available
    // throughput. Leaving the restricted path still observes upgrade delay.
    mutating func restrictedTarget(_ tracks:[Streams.Track],current:Streams.Track,cap:Int,now:Double) -> Streams.Track? {
        guard cap > 0,current.id > cap,now.isFinite,now >= 0,tracks.contains(current),
              let family = VideoCodec.family(current.codec) else { return nil }
        let target = tracks.filter {
            $0.id > 0 && $0.id <= cap && $0.bandwidth > 0 && $0.hasDashByteRanges &&
                VideoCodec.family($0.codec) == family && Self.sameRange($0.id,current.id)
        }.max { a,b in a.id != b.id ? a.id < b.id : a.bandwidth < b.bandwidth }
        if target != nil { decision = now; interrupt() }
        return target
    }

    // Supply a monotonic timestamp and recent video-only throughput in
    // bits/sec. Zero indicates no new bytes and cannot justify an upgrade.
    mutating func target(ladder:[Streams.Track],current:Streams.Track,now:Double,
                         throughput:Double,buffer:Double,waiting:Bool,rate:Double) -> Streams.Track? {
        guard now.isFinite,now >= 0,throughput.isFinite,throughput >= 0,
              buffer.isFinite,buffer >= 0,rate.isFinite,(0.1...8).contains(rate),
              ladder.count >= 2,let index = ladder.firstIndex(of:current),
              let family = VideoCodec.family(current.codec) else {
            clearEvidence()
            return nil
        }
        if ladder != samples || source != current {
            var previous = 0
            for track in ladder {
                guard track.hasDashByteRanges,track.bandwidth > previous,
                      VideoCodec.family(track.codec) == family,Self.sameRange(track.id,current.id)
                else { clearEvidence(); return nil }
                previous = track.bandwidth
            }
            samples = ladder
            source = current
            clearEvidence()
        }
        if let lastTime {
            guard now > lastTime else { clearEvidence(); return nil }
            if now - lastTime > 3 || abs(rate - lastRate) > 0.01 { clearEvidence() }
        }
        lastTime = now
        lastRate = rate
        let elapsed = decision.map { now - $0 } ?? .infinity
        let runway = buffer / rate
        let budget = throughput / rate
        let demand = Double(current.bandwidth)
        let lower = ladder.prefix(index).filter { $0.id <= current.id }
        let higher = ladder.dropFirst(index + 1).first { $0.id >= current.id }
        let starvation = waiting && runway < 1.5 && budget < demand
        let urgent = stalled.sustained(starvation,now:now,seconds:2,minimum:3)
        let weak = slow.sustained(runway < 6 && budget > 0 && budget < demand * 0.92,
                                  now:now,seconds:3,minimum:3)
        let headroom = higher.map { budget >= Double($0.bandwidth) * 1.4 } ?? false
        let strong = fast.sustained(!waiting && runway >= 10 && headroom,
                                    now:now,seconds:10,minimum:6)
        let choice:Streams.Track?
        if elapsed >= 6,(urgent || weak),!lower.isEmpty {
            // With no reliable measurement, try one step down. A measured
            // shortage can skip tiers to avoid repeated AVPlayer restarts.
            if budget > 0 {
                choice = lower.last { Double($0.bandwidth) <= budget * 0.80 } ?? lower.first
            } else { choice = lower.last }
        } else if elapsed >= 20,strong {
            choice = higher
        } else { return nil }
        guard let choice else { return nil }
        decision = now
        clearEvidence()
        return choice
    }
}
