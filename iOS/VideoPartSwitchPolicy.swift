// GPL-3.0 · VideoPlaybackViewModel.switchPage and VideoDetailSessionPolicy.
// A tap reserves the target CID. The active detail remains committed until
// the new stream and its optional history have returned to the same visit.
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
    enum Action:Equatable { case unavailable,keep,cancel,prepare }
    static func action(_ target:Int,for origin:Origin,known:Bool,pending:Selection?) -> Action {
        guard known,target > 0,origin.cid > 0,origin.bv.hasPrefix("BV") else { return .unavailable }
        if target == origin.cid { return pending == nil ? .keep : .cancel }
        if pending?.origin == origin,pending?.cid == target { return .keep }
        return .prepare
    }
}
