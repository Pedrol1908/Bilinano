// GPL-3.0 · BluetoothAudioExperiencePolicy, MiniPlayerManager and PlaybackService.
// iOS delivers a completed command, without the Android key-down/key-up pair.
import Foundation

// MonoDownmixAudioSink + LoudnessNormalizationAudioProcessor. Keep a single
// block's gain across both planes. No heap buffers, locks or dispatch in render.
struct StereoPCM {
    struct Mode:Equatable,Sendable {
        var mono = false
        var normalize = false
        var enabled:Bool { mono || normalize }
        static let monoKey = "playerMonoDownmix"
        static let normalizeKey = "playerLoudnessNormalization"
        static func read(_ defaults:UserDefaults = .standard) -> Self {
            Self(mono:defaults.bool(forKey:monoKey),normalize:defaults.bool(forKey:normalizeKey))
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
    init(_ mode:Mode) { self.mode = mode }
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
        guard mode.normalize else { return }
        adjust(sum,frames)
        for frame in 0..<frames {
            let i = frame*step
            a[i] = Int16(clamping:Int(Float(a[i])*gain))
            b[i] = Int16(clamping:Int(Float(b[i])*gain))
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
        guard mode.normalize else { return }
        adjust(sum,frames)
        for frame in 0..<frames {
            let i = frame*step
            a[i] = min(1,max(-1,a[i]*gain))
            b[i] = min(1,max(-1,b[i]*gain))
        }
    }
}

// BluetoothDisconnectRewindTracker. No device identifier is persisted.
// A route change can pause, but it never starts playback on a different output.
struct BluetoothPlaybackResume {
    static let key = "bluetoothDisconnectRewindEnabled"
    enum Route { case media,call,other,unknown }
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
    }
    private var ticket:Ticket?
    var pending:Bool { ticket != nil }
    var destination:Double? {
        guard let ticket,ticket.position >= 3 else { return nil }
        return ticket.position - 2.5
    }
    mutating func clear() { ticket = nil }
    mutating func disconnected(previous:Route,current:Route,enabled:Bool,active:Bool,live:Bool,
                               target:Target?,now:TimeInterval,position:Double,revision:UInt) {
        clear()
        guard previous == .media,current == .other,enabled,active,!live,let target,
              now.isFinite,now >= 0,position.isFinite,position >= 0 else { return }
        ticket = Ticket(target:target,time:now,position:position,revision:revision)
    }
    mutating func consume(target:Target?,enabled:Bool,route:Route,now:TimeInterval,
                          position:Double,revision:UInt,seekable:Bool,nativeRate:Double = 0) -> Plan? {
        defer { clear() }
        guard let ticket,ticket.target == target,enabled,route == .media || route == .other,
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
    func target(clock:Double,duration:Double,live:Bool) -> Double? {
        guard !live,clock.isFinite,duration.isFinite,duration > 0 else { return nil }
        let value:Double
        switch self {
        case .seek(let time): value = time
        case .skip(let distance):
            guard distance != 0,distance.isFinite else { return nil }
            value = clock + distance
        default: return nil
        }
        return value.isFinite ? max(0,min(value,duration)) : nil
    }
}

// Multiple AVPlayer instances can exist during navigation. An old remote
// event has no authority over the new player, even with the same BV and CID.
struct PlayerRemoteSession {
    let id:UUID
    private var last:Double?
    init(_ id:UUID) { self.id = id }
    mutating func receive(session:UUID,time:Double,active:Bool) -> Bool {
        guard active,id == session,time.isFinite,time >= 0 else { return false }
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
    static func adjacent(current:Int?,count:Int,next:Bool,wrap:Bool) -> Int? {
        guard count > 1,let i = current,i >= 0,i < count else { return nil }
        let j = i + (next ? 1 : -1)
        if (0..<count).contains(j) { return j }
        return wrap ? (next ? 0 : count - 1) : nil
    }
}
