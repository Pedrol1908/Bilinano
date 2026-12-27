// GPL-3.0 · VideoPlaybackViewModel.switchPage and VideoDetailSessionPolicy.
// A tap reserves the target CID. The active detail remains committed until
// both tracks have prerolled at the selected position for this visit.
import Foundation

enum VideoPartSwitchPolicy {
    struct Origin:Sendable,Equatable {
        let scope:HistoryScope
        let visit,pair:UUID
        let detail:UUID?
        let bv:String
        let cid:Int
        let seek:UInt
    }
    struct Selection:Sendable,Equatable {
        let id = UUID()
        let origin:Origin
        let cid:Int
        let play:Bool
        let command:UInt
        let initiallyRunning:Bool
        var completedAt:UInt?

        func current(_ selection:Self?,at current:Origin?) -> Bool {
            selection?.id == id && current == origin
        }
        func autoplay(command:UInt,running:Bool) -> Bool {
            // A natural end is not a user pause. A subsequent explicit
            // command still owns the intent, including Play followed by Pause.
            if let completedAt,completedAt == command { return play }
            if self.command != command || running != initiallyRunning { return running }
            return play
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
        enum Step:Equatable { case wait,ready,failed,expired }
        func step(elapsed:TimeInterval,videoReady:Bool,audioReady:Bool,failed:Bool) -> Step {
            guard elapsed.isFinite,elapsed >= 0,elapsed < 10 else { return .expired }
            guard !failed,position >= 0,speed.isFinite,speed > 0 else { return .failed }
            return videoReady && (audio == nil || audioReady) ? .ready : .wait
        }
        func reusable(video:URL,sound:URL?,at:Int,speed:Float,now:TimeInterval) -> Bool {
            guard picture == video,audio == sound,position == at,self.speed == speed,
                  PlaybackCDN.allowed(video,now:now) else { return false }
            return sound.map { PlaybackCDN.allowed($0,now:now) } ?? true
        }
    }
    enum Action:Equatable { case unavailable,keep,cancel,prepare }
    static func action(_ target:Int,for origin:Origin,known:Bool,pending:Selection?) -> Action {
        guard known,target > 0,origin.cid > 0,origin.bv.hasPrefix("BV") else { return .unavailable }
        if target == origin.cid { return pending == nil ? .keep : .cancel }
        if pending?.origin == origin,pending?.cid == target { return .keep }
        return .prepare
    }
}
