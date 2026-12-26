// GPL-3.0 · BiliPai CastLiveUpdateCoordinator, LiveUpdatePolicy and LiveUpdateActionReceiver.
import Foundation

struct PlayerTelevisionRemotePolicy:Sendable {
    enum Action:Equatable,Sendable { case play,pause,toggle,stop }
    struct State:Equatable,Sendable {
        let id:UUID
        let title:String
        let device:String
        let playing:Bool
        let buffering:Bool
        let position:Double
        let duration:Double
        let hidden:Bool

        init(id:UUID,title:String,device:String,playing:Bool,buffering:Bool,
             position:Double,duration:Double,hidden:Bool) {
            self.id = id
            self.hidden = hidden
            let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
            let receiver = device.trimmingCharacters(in:.whitespacesAndNewlines)
            self.title = hidden ? "BiliPai" : (name.isEmpty ? "投屏播放" : name)
            self.device = hidden ? "" : (receiver.isEmpty ? "投屏设备" : receiver)
            self.playing = playing
            self.buffering = buffering
            let total = duration.isFinite && duration > 0 ? duration : 0
            self.duration = total
            self.position = position.isFinite && total > 0 ? min(total,max(0,position)) : 0
        }
        var percent:Int? {
            guard duration > 0 else { return nil }
            let value = position <= Double.greatestFiniteMagnitude / 100 ? position * 100 / duration : (position / duration) * 100
            return min(100,max(0,Int(value)))
        }
        var rate:Float { playing && !buffering ? 1 : 0 }
        var status:String {
            if buffering { return "缓冲中" }
            return playing ? "正在投屏" : "已暂停"
        }
        var detail:String? { hidden ? nil : "\(status) · \(device)" }
    }

    private var published:State?
    private var publishedAt:Double = 0

    // Progress updates are coalesced. A changed receiver, session, privacy
    // mode or transport state must replace the old entry immediately.
    mutating func publish(_ state:State,at now:Double) -> Bool {
        guard now.isFinite,now >= 0 else { return false }
        if let last = published,last.id == state.id,last.title == state.title,
           last.device == state.device,last.hidden == state.hidden,
           last.playing == state.playing,last.buffering == state.buffering,now >= publishedAt {
            let elapsed = now-publishedAt
            guard last != state,elapsed >= 5 || (elapsed >= 2 && last.percent != state.percent) else { return false }
        }
        published = state
        publishedAt = now
        return true
    }

    static func action(_ requested:Action,id:UUID,current:UUID?,enabled:Bool,playing:Bool) -> Action? {
        guard enabled,id == current else { return nil }
        switch requested {
        case .toggle: return playing ? .pause : .play
        case .play: return playing ? nil : .play
        case .pause: return .pause
        case .stop: return .stop
        }
    }
}
