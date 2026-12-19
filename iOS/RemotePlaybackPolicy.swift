// GPL-3.0 · BluetoothAudioExperiencePolicy, MiniPlayerManager and PlaybackService.
// iOS delivers a completed command, without the Android key-down/key-up pair.
import Foundation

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
