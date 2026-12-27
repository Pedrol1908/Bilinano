// GPL-3.0 · BluetoothAudioExperiencePolicy, MiniPlayerManager and PlaybackService.
// iOS delivers a completed command, without the Android key-down/key-up pair.
import Foundation

// PlayerAudioEffectPolicy. Cutoffs are the upper edges of bands, not
// peaking-EQ centres. MediaToolbox has no DynamicsProcessing equivalent.
enum PlaybackSoundPreset:String,CaseIterable,Sendable {
    case off,loudness,night = "night_voice",commute = "commute_voice",bass = "bass_clear"
    static let key = "playerAudioEffectPreset"
    static let gainKey = "playerAmplification"
    static let safeKey = "playerAmplificationProtection"
    var title:String {
        switch self {
        case .off: return "原声直出"
        case .loudness: return "响度均衡"
        case .night: return "夜间人声"
        case .commute: return "通勤人声"
        case .bass: return "低频通透"
        }
    }
    struct Profile {
        let eq:(Float,Float,Float,Float,Float)
        var threshold:Float = -18
        var ratio:Float = 1
        var boost:Float = 0
        var limit:Float = -1.5
    }
    var profile:Profile {
        switch self {
        case .off: return Profile(eq:(0,0,0,0,0))
        case .loudness: return Profile(eq:(0,0.5,1,0.5,0),threshold:-20,ratio:3.2,boost:3.5,limit:-1)
        case .night: return Profile(eq:(-3.5,-1,2.5,3,-1.5),threshold:-24,ratio:4,boost:4,limit:-2)
        case .commute: return Profile(eq:(-5.5,-1,3.5,2,-1),threshold:-22,ratio:3.5,boost:3)
        case .bass: return Profile(eq:(3,1.5,0,1.5,2.5))
        }
    }
    static func gain(_ value:Float) -> Float {
        value.isFinite ? (min(3,max(1,value))*20).rounded()/20 : 1
    }
    static func resetGain(_ value:Float,protected:Bool,headphones:Bool,changed:Bool) -> Bool {
        protected && headphones && changed && value.isFinite && value > 1.01
    }
}

// Coefficients are prepared outside the render loop. A matched pair of
// one-pole differences reconstructs a flat response at unity band gain.
// Use one reduction per stereo pair so a peak cannot move the stereo image.
struct PlaybackDynamics {
    private struct Filter {
        let a:Float
        var value:Float = 0
        init(_ cutoff:Float,_ rate:Float) {
            a = cutoff >= rate/2 ? 1 : 1-expf(-2*Float.pi*cutoff/rate)
        }
        mutating func low(_ x:Float) -> Float {
            value += a*(x-value)
            return value
        }
    }
    private struct Channel {
        var a,b,c,d,e,split:Filter
        let g:(Float,Float,Float,Float,Float)
        init(_ profile:PlaybackSoundPreset.Profile,_ rate:Float) {
            a = Filter(120,rate)
            b = Filter(460,rate)
            c = Filter(1800,rate)
            d = Filter(7000,rate)
            e = Filter(20000,rate)
            split = Filter(300,rate)
            let q = profile.eq
            func linear(_ db:Float) -> Float { powf(10,db/20) }
            g = (linear(q.0),linear(q.1),linear(q.2),linear(q.3),linear(q.4))
        }
        mutating func equalize(_ x:Float) -> Float {
            let p = a.low(x),q = b.low(x),r = c.low(x),s = d.low(x),t = e.low(x)
            let first = p*g.0+(q-p)*g.1+(r-q)*g.2
            return first+(s-r)*g.3+(t-s)*g.4+(x-t)
        }
    }
    private struct Compressor {
        let threshold,ratio,boost,knee,attack,release:Float
        var reduction:Float = 0
        init(_ threshold:Float,_ ratio:Float,_ boost:Float,_ knee:Float,_ attack:Float,_ release:Float,_ rate:Float) {
            self.threshold = threshold
            self.ratio = ratio
            self.boost = boost
            self.knee = knee
            self.attack = 1-expf(-1000/(rate*attack))
            self.release = 1-expf(-1000/(rate*release))
        }
        mutating func level(_ l:Float,_ r:Float) -> Float {
            let peak = max(abs(l),abs(r))
            let delta = 20*log10f(max(0.0000001,peak))-threshold
            let over:Float
            if delta <= -knee/2 { over = 0 }
            else if delta >= knee/2 { over = delta }
            else {
                let offset = delta+knee/2
                over = offset*offset/(2*knee)
            }
            let target = over*(1-1/ratio)
            reduction += (target-reduction)*(target > reduction ? attack : release)
            return powf(10,(boost-reduction)/20)
        }
    }
    private var left,right:Channel
    private var low,high,limiter:Compressor
    private let useEQ,useBands:Bool
    private let gain:Float
    init(_ preset:PlaybackSoundPreset,gain:Float,sampleRate:Double) {
        let rate = Float(sampleRate.isFinite && (8000...384000).contains(sampleRate) ? sampleRate : 48000)
        let profile = preset.profile
        left = Channel(profile,rate)
        right = Channel(profile,rate)
        useEQ = preset != .off
        useBands = profile.ratio > 1
        self.gain = PlaybackSoundPreset.gain(gain)
        low = Compressor(profile.threshold+2,profile.ratio,profile.boost*0.6,6,12,120,rate)
        high = Compressor(profile.threshold,profile.ratio,profile.boost,6,8,90,rate)
        limiter = Compressor(profile.limit,10,0,0,2,40,rate)
    }
    mutating func process(_ a:Float,_ b:Float) -> (Float,Float) {
        var l = (a.isFinite ? min(8,max(-8,a)) : 0)*gain
        var r = (b.isFinite ? min(8,max(-8,b)) : 0)*gain
        if useEQ {
            l = left.equalize(l)
            r = right.equalize(r)
        }
        if useBands {
            let x = left.split.low(l),y = right.split.low(r)
            let lower = low.level(x,y),upper = high.level(l-x,r-y)
            l = x*lower+(l-x)*upper
            r = y*lower+(r-y)*upper
        }
        if useEQ || gain > 1.01 {
            let factor = limiter.level(l,r)
            l *= factor
            r *= factor
        }
        // Do not hard-clip left and right independently during limiter attack.
        let peak = max(1,abs(l),abs(r))
        return (l/peak,r/peak)
    }
}

// MonoDownmixAudioSink + LoudnessNormalizationAudioProcessor. Keep a single
// block's gain across both planes. No heap buffers, locks or dispatch in render.
struct StereoPCM {
    struct Mode:Equatable,Sendable {
        var mono = false
        var normalize = false
        var effect:PlaybackSoundPreset = .off
        var amplification:Float = 1
        var dynamics:Bool { effect != .off || amplification > 1.01 }
        var enabled:Bool { mono || normalize || dynamics }
        static let monoKey = "playerMonoDownmix"
        static let normalizeKey = "playerLoudnessNormalization"
        static func read(_ defaults:UserDefaults = .standard) -> Self {
            Self(mono:defaults.bool(forKey:monoKey),normalize:defaults.bool(forKey:normalizeKey),
                 effect:PlaybackSoundPreset(rawValue:defaults.string(forKey:PlaybackSoundPreset.key) ?? "") ?? .off,
                 amplification:PlaybackSoundPreset.gain(defaults.float(forKey:PlaybackSoundPreset.gainKey)))
        }
    }
    struct Startup {
        private var last:Double?
        private var played = 0.0
        mutating func expired(status:Int,time:Double,playing:Bool) -> Bool {
            if status < 0 { return true }
            if status > 0 { self = Self(); return false }
            guard playing,time.isFinite,time >= 0 else { last = nil; return false }
            defer { last = time }
            guard let last else { return false }
            let delta = time-last
            if delta > 0,delta < 2 { played += delta }
            return played >= 4
        }
    }
    let mode:Mode
    private(set) var gain:Float = 1
    private var preparedRate:Double = 48000
    private var dynamics:PlaybackDynamics
    init(_ mode:Mode) {
        self.mode = mode
        dynamics = PlaybackDynamics(mode.effect,gain:mode.amplification,sampleRate:48000)
    }
    mutating func prepare(_ rate:Double) {
        guard rate != preparedRate else { return }
        preparedRate = rate
        dynamics = PlaybackDynamics(mode.effect,gain:mode.amplification,sampleRate:rate)
    }
    static func allowed(_ url:URL?,live:Bool,external:Bool) -> Bool {
        guard !live,!external,let url,url.isFileURL || url.scheme == "https" else { return false }
        return ["mp4","m4a","m4s","mov","aac","flac"].contains(url.pathExtension.lowercased())
    }
    private mutating func adjust(_ power:Double,_ frames:Int) {
        let rms = Float(sqrt(power/(Double(frames)*2)))
        if rms.isFinite,rms > 0.0001 {
            let target:Float = min(2.4,max(0.4,0.1/rms))
            gain += (target-gain)*0.08
        }
    }
    // The caller checks buffer lengths and packing before binding the pointers.
    mutating func render(_ a:UnsafeMutablePointer<Int16>,_ b:UnsafeMutablePointer<Int16>,frames:Int,step:Int) {
        guard frames > 0,mode.enabled else { return }
        var sum = 0.0
        for frame in 0..<frames {
            let i = frame*step
            if mode.mono {
                let sample = Int16((Int(a[i])+Int(b[i]))/2)
                a[i] = sample
                b[i] = sample
            }
            if mode.normalize {
                let l = Double(a[i])/32768,r = Double(b[i])/32768
                sum += l*l+r*r
            }
        }
        guard mode.normalize || mode.dynamics else { return }
        if mode.normalize { adjust(sum,frames) }
        for frame in 0..<frames {
            let i = frame*step
            let l = Int16(clamping:Int(Float(a[i])*gain))
            let r = Int16(clamping:Int(Float(b[i])*gain))
            if mode.dynamics {
                let pair = dynamics.process(Float(l)/32768,Float(r)/32768)
                a[i] = Int16(clamping:Int(pair.0*32768))
                b[i] = Int16(clamping:Int(pair.1*32768))
            } else {
                a[i] = l
                b[i] = r
            }
        }
    }
    mutating func render(_ a:UnsafeMutablePointer<Float>,_ b:UnsafeMutablePointer<Float>,frames:Int,step:Int) {
        guard frames > 0,mode.enabled else { return }
        var sum = 0.0
        for frame in 0..<frames {
            let i = frame*step
            let left:Float = a[i].isFinite ? a[i] : 0
            let right:Float = b[i].isFinite ? b[i] : 0
            let mono = left*0.5 + right*0.5
            a[i] = mode.mono ? mono : left
            b[i] = mode.mono ? mono : right
            if mode.normalize {
                let l = Double(a[i]),r = Double(b[i])
                sum += l*l+r*r
            }
        }
        guard mode.normalize || mode.dynamics else { return }
        if mode.normalize { adjust(sum,frames) }
        for frame in 0..<frames {
            let i = frame*step
            let l = min(1,max(-1,a[i]*gain))
            let r = min(1,max(-1,b[i]*gain))
            if mode.dynamics {
                let pair = dynamics.process(l,r)
                a[i] = pair.0
                b[i] = pair.1
            } else {
                a[i] = l
                b[i] = r
            }
        }
    }
}

// BluetoothDisconnectRewindTracker. No device identifier is persisted.
// A route change can pause, but it never starts playback on a different output.
struct BluetoothPlaybackResume {
    static let key = "bluetoothDisconnectRewindEnabled"
    enum Route { case media,call,other,unknown }
    // iOS can report the speaker before oldDeviceUnavailable. Remember the
    // transition briefly, never the device name, UID or an instruction to play.
    struct RouteHistory {
        private var last:Route = .unknown
        private var lastPair:UUID?
        private var exit:(pair:UUID,time:TimeInterval)?

        @discardableResult
        mutating func observe(_ route:Route,pair:UUID,now:TimeInterval) -> Bool {
            guard route != .unknown else { return false }
            let from:Route = lastPair == pair ? last : .unknown
            if lastPair != pair { exit = nil }
            lastPair = pair
            last = route
            if route == .media || route == .call {
                exit = nil
            } else if from == .media,now.isFinite,now >= 0 {
                exit = (pair,now)
            }
            return from == .call && route == .media
        }

        mutating func removed(_ previous:Route?,current:Route,pair:UUID,now:TimeInterval) -> Route {
            // Consume the exit once. The following ordinary route observation
            // must not recreate it for a second pause or a different track.
            defer {
                exit = nil
                if current == .other { last = .other; lastPair = pair }
                else if current == .unknown { last = .unknown; lastPair = nil }
            }
            if let previous { return previous }
            if current == .other,let exit,exit.pair == pair,now.isFinite,
               (0...2).contains(now - exit.time) { return .media }
            if lastPair != pair && last != .other { return .unknown }
            return last
        }
    }
    struct Target:Equatable {
        let media:String
        let owner:HistoryScope
        let player:UUID
        let pair:UUID
    }
    struct Plan:Equatable {
        let rewind:Double?
    }
    private struct Ticket {
        let target:Target
        let time:TimeInterval
        let position:Double
        let revision:UInt
        // Only for an explicit noisy pause with zero output ports. Multiple
        // ports, external receivers and HFP do not prove a Bluetooth loss.
        var awaitingIntent:UInt?
    }
    private var ticket:Ticket?
    var pending:Bool { ticket != nil }
    var waitingForOutput:Bool { ticket?.awaitingIntent != nil }
    mutating func resolveOutput(_ output:Route,empty:Bool,target:Target?,enabled:Bool,
                                intent:UInt,revision:UInt,now:TimeInterval) {
        guard let value = ticket,let command = value.awaitingIntent else { return }
        guard enabled,value.target == target,command == intent,value.revision == revision,
              now.isFinite,(0...2).contains(now - value.time) else { clear(); return }
        if empty && output == .unknown { return }
        guard !empty,output == .other else { clear(); return }
        // Keep the time and position of the original pause. A late route
        // notification cannot restart the ten-minute resume interval.
        ticket?.awaitingIntent = nil
    }
    func duplicateRemoval(target:Target?,now:TimeInterval) -> Bool {
        guard let ticket,ticket.target == target,now.isFinite else { return false }
        return (0...2).contains(now - ticket.time)
    }
    var destination:Double? {
        guard let ticket,ticket.awaitingIntent == nil,ticket.position >= 3 else { return nil }
        return ticket.position - 2.5
    }
    mutating func clear() { ticket = nil }
    mutating func disconnected(previous:Route,current:Route,enabled:Bool,active:Bool,live:Bool,
                               target:Target?,now:TimeInterval,position:Double,revision:UInt,
                               emptyOutputIntent:UInt? = nil) {
        clear()
        let unresolved = current == .unknown && emptyOutputIntent != nil
        guard previous == .media,current == .other || unresolved,enabled,active,!live,let target,
              now.isFinite,now >= 0,position.isFinite,position >= 0 else { return }
        ticket = Ticket(target:target,time:now,position:position,revision:revision,
                        awaitingIntent:unresolved ? emptyOutputIntent : nil)
    }
    mutating func consume(target:Target?,enabled:Bool,route:Route,now:TimeInterval,
                          position:Double,revision:UInt,seekable:Bool,nativeRate:Double = 0) -> Plan? {
        defer { clear() }
        guard let ticket,ticket.awaitingIntent == nil,ticket.target == target,enabled,route == .media || route == .other,
              now.isFinite,(0...600).contains(now-ticket.time),position.isFinite,position >= 0 else { return nil }
        // Native controls can scrub while paused without changing our revision.
        // Allow a short interval for the ordinary AVKit playback observer.
        // AVKit may have advanced one 160 ms observation interval at up to
        // 8x. Use the actual disconnect point for both eligibility and target.
        let speed = nativeRate.isFinite ? min(8,max(0,nativeRate)) : 0
        let delta = position - ticket.position
        let unchanged = revision == ticket.revision && delta >= -0.1 && delta <= 0.1 + 0.16*speed
        guard unchanged,seekable else { return Plan(rewind:nil) }
        return Plan(rewind:destination)
    }
    // PlayerVolumeFadeController.fadeIn: quadratic ease-out over 320 ms.
    // Count audible running time only. A loading gap cannot consume the ramp.
    struct Fade {
        private var last:TimeInterval?
        private var elapsed:TimeInterval = 0
        mutating func advance(now:TimeInterval,running:Bool) -> Float {
            if running,now.isFinite,let last,now >= last { elapsed += min(now-last,0.032) }
            last = running && now.isFinite ? now : nil
            let remaining = max(0,1-elapsed/0.32)
            return Float(1-remaining*remaining)
        }
    }
}

enum MediaButtonMode:String,CaseIterable,Sendable {
    case queue, smart = "smart_seek", seek = "seek_15s"
    static let key = "bluetoothMediaButtonBehavior"
    static func current() -> Self {
        Self(rawValue:UserDefaults.standard.string(forKey:key) ?? "") ?? .queue
    }
    var label:String {
        switch self {
        case .queue: return "切集或切曲"
        case .smart: return "智能切换"
        case .seek: return "快进或快退 15 秒"
        }
    }
    enum Step:Equatable { case skip(Int), track, unavailable }
    func step(next:Bool,hasTrack:Bool,live:Bool) -> Step {
        if !live && (self == .seek || (self == .smart && !hasTrack)) { return .skip(next ? 15 : -15) }
        return hasTrack ? .track : .unavailable
    }
}

enum PlayerRemoteCommand:Equatable,Sendable {
    case play, pause, toggle, next, previous, seek(Double), skip(Double)
    // A telephone interruption may have paused both players while a
    // resumption grant is still waiting for the media route. A fresh Pause
    // (including headset Stop) can revoke it. No command can promote it.
    func allowed(interrupted:Bool,awaitingRoute:Bool) -> Bool {
        if !interrupted && !awaitingRoute { return true }
        return self == .pause || (self == .toggle && awaitingRoute)
    }
    func target(clock:Double,duration:Double,live:Bool,actual:Double? = nil,pending:Bool = false) -> Double? {
        guard !live,clock.isFinite,duration.isFinite,duration > 0 else { return nil }
        let value:Double
        switch self {
        case .seek(let time): value = time
        case .skip(let distance):
            guard distance != 0,distance.isFinite else { return nil }
            // seekByBluetoothStep reads the actual player position. During
            // an outstanding seek AVPlayer may still report the old time,
            // so successive presses must build on the last requested time.
            if !pending,let actual,actual.isFinite,actual >= 0,actual <= duration {
                value = actual + distance
            } else { value = clock + distance }
        default: return nil
        }
        return value.isFinite ? max(0,min(value,duration)) : nil
    }
}

// Each installed set of MediaPlayer handlers owns exactly one inbox. Post a
// single actor hop for a burst, preserving individual taps and intervening
// Pause commands. The lock protects only the synchronous callback handoff.
final class PlayerRemoteInbox:@unchecked Sendable {
    struct Press:Sendable {
        let action:PlayerRemoteCommand
        let timestamp:Double
        let arrived:ContinuousClock.Instant
        let mode:MediaButtonMode?
        func permits(_ current:MediaButtonMode) -> Bool { mode == nil || mode == current }
    }
    private let lock = NSLock()
    private var pending:[Press] = []
    func enqueue(_ action:PlayerRemoteCommand,time:Double,arrived:ContinuousClock.Instant,
                 mode:MediaButtonMode? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let schedule = pending.isEmpty
        pending.append(.init(action:action,timestamp:time,arrived:arrived,mode:mode))
        return schedule
    }
    // MediaPlayer reports a toggle without its intended direction. At a
    // route or decoder boundary keep an already requested pause as a pause.
    // An old Play, skip or seek cannot be reinterpreted on the new item.
    func preservePause(in session:PlayerRemoteSession,active:Bool,through cutoff:ContinuousClock.Instant) {
        guard active else { return }
        lock.lock()
        defer { lock.unlock() }
        var previous = session
        for i in pending.indices {
            let press = pending[i]
            guard press.arrived <= cutoff,press.action == .pause || press.action == .toggle,
                  previous.receive(session:session.id,time:press.timestamp,active:true,
                                   command:press.action,arrived:press.arrived) else { continue }
            if press.action == .toggle {
                pending[i] = Press(action:.pause,timestamp:press.timestamp,arrived:press.arrived,mode:nil)
            }
            // Only the first pause has authority to stop outgoing playback.
            return
        }
    }
    // AVAudioSession can offer a resume before the handler's actor hop.
    // Consult a copy so neither ordering nor delivery is consumed here.
    func hasPendingPause(in session:PlayerRemoteSession) -> Bool {
        lock.lock()
        let batch = pending
        lock.unlock()
        var receiver = session
        for press in batch where press.action == .pause || press.action == .toggle {
            if receiver.receive(session:session.id,time:press.timestamp,active:true,
                                command:press.action,arrived:press.arrived) { return true }
        }
        return false
    }
    func drain() -> [Press] {
        lock.lock()
        defer { lock.unlock() }
        let batch = pending
        pending = []
        return batch
    }
}

// Multiple AVPlayer instances can exist during navigation. An old remote
// event has no authority over the new player, even with the same BV and CID.
struct PlayerRemoteSession {
    let id:UUID
    private var last:Double?
    // MiniPlayerManager.clearPendingMediaButtonPress. On iOS the command is
    // complete when MediaPlayer delivers it, but its main actor hop can race
    // a timer, reconnect or item replacement. Keep this clock separate from
    // the opaque system event timestamp used for ordering and deduplication.
    private var boundary:ContinuousClock.Instant?
    private var pauseBoundary:ContinuousClock.Instant?
    // A queue can change the destination without changing the Next or
    // Previous button state. Never redirect a pending press to a new row.
    enum Destination:Equatable {
        case part(bv:String,cid:Int)
        case video(key:String,aid:Int,episode:Int,back:Bool)
        case portrait(visit:UUID,slot:String,key:String,aid:Int,pause:UInt)
        // A shuffled listener draws the actual next track only on dispatch.
        // Retain the traversal inputs rather than predicting its random draw.
        case listen(visit:ListenQueuePolicy.Visit,order:ListenOrderPolicy,source:String,parts:[Int])
    }
    private var previousBoundary,nextBoundary:ContinuousClock.Instant?
    private var previousTarget,nextTarget:Destination?
    private var navigation:(previous:MediaButtonMode.Step,next:MediaButtonMode.Step)?
    init(_ id:UUID) { self.id = id }
    mutating func discardPending(preservingPause:Bool = false,at instant:ContinuousClock.Instant = ContinuousClock().now) {
        boundary = instant
        if !preservingPause { pauseBoundary = instant }
    }
    // Rebinding Android's queue-aware session clears pending key presses.
    // Do not reinterpret a queued Next as a 15-second seek, or vice versa.
    mutating func publish(previous:MediaButtonMode.Step,next:MediaButtonMode.Step,
                          previousTarget:Destination? = nil,nextTarget:Destination? = nil,
                          at instant:ContinuousClock.Instant = ContinuousClock().now) {
        if let navigation {
            if navigation.previous != previous || (previous == .track && self.previousTarget != previousTarget) {
                previousBoundary = instant
            }
            if navigation.next != next || (next == .track && self.nextTarget != nextTarget) {
                nextBoundary = instant
            }
        }
        self.previousTarget = previousTarget
        self.nextTarget = nextTarget
        navigation = (previous,next)
    }
    func matches(next:Bool,target:Destination?) -> Bool {
        navigation != nil && (next ? nextTarget : previousTarget) == target
    }
    mutating func receive(session:UUID,time:Double,active:Bool,command:PlayerRemoteCommand? = nil,
                          arrived:ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard active,id == session,time.isFinite,time >= 0 else { return false }
        if let cutoff = command == .pause ? pauseBoundary : boundary,arrived <= cutoff { return false }
        if command == .next,let nextBoundary,arrived <= nextBoundary { return false }
        if command == .previous,let previousBoundary,arrived <= previousBoundary { return false }
        if let last,time <= last { return false }
        last = time
        return true
    }
    // MiniPlayerManager resolves an explicit part before a generic video row.
    // Multiple parts share a BV. The first BV match may not be the active one.
    static func playlistIndex(of source:Media,in entries:[Media]) -> Int? {
        guard !source.id.isEmpty else { return nil }
        if let exact = entries.firstIndex(where:{ $0.key == source.key }) { return exact }
        return entries.firstIndex { $0.id == source.id && $0.cid == 0 }
    }
    // MediaQueueSyncPolicy: publish an index only for an identifiable active
    // item. A count alone would describe the wrong queue on a replacement.
    struct QueuePosition:Equatable {
        let index,count:Int
        init?(_ current:Int?,count:Int,reversed:Bool = false) {
            guard count > 1,let current,current >= 0,current < count else { return nil }
            self.count = count
            index = reversed ? count - 1 - current : current
        }
        init?(source:Media,entries:[Media]) {
            guard source.episode == 0,!source.bv.isEmpty,
                  let selected = PlayerRemoteSession.playlistIndex(of:source,in:entries),
                  entries[selected].bv == source.bv,entries[selected].episode == 0,
                  source.aid <= 0 || entries[selected].aid <= 0 || entries[selected].aid == source.aid else { return nil }
            self.init(selected,count:entries.count)
        }
    }
    static func adjacent(current:Int?,count:Int,next:Bool,wrap:Bool) -> Int? {
        guard count > 1,let i = current,i >= 0,i < count else { return nil }
        let j = i + (next ? 1 : -1)
        if (0..<count).contains(j) { return j }
        return wrap ? (next ? 0 : count - 1) : nil
    }
}
