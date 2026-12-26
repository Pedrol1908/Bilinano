// GPL-3.0 · AudioBarReturnPolicy, AudioNowPlayingSession and AudioNowPlayingVisibilityPolicy.
import Foundation

enum AudioBarPolicy {
    static let enabledKey = "audioNowPlayingBarEnabled"
    static let opensAudioKey = "audioNowPlayingBarOpensAudioMode"
    static let closeKey = "audioNowPlayingBarDeleteButton"

    // The bar can survive a stop. It must not own a player, stream, cookies,
    // activation token or detached display. Keep idle bookmarks in memory.
    struct Moment {
        let item:Media
        let position:Int
        let online:Bool
        let playing:Bool
        init?(_ item:Media,clock:Double,duration:Double,online:Bool,playing:Bool) {
            guard VideoUpNext.eligible(item),item.cid > 0,clock.isFinite,clock >= 0,
                  duration.isFinite,duration >= 0 else { return nil }
            self.item = item
            position = OfflineParts.listenPosition(from:item,to:item,seconds:clock,duration:duration)
            self.online = online
            self.playing = playing
        }
    }
    struct Session:Identifiable {
        let id:UUID
        let scope:HistoryScope
        // A nil bookmark follows the current listener's clock, even after
        // resolution changes an entry's CID. A stopped video freezes its CID.
        let bookmark:Moment?
        func accepts(id expected:UUID,scope current:HistoryScope,user:Int?,locked:Bool) -> Bool {
            !locked && id == expected && scope.accepts(current,loggedIn:user)
        }
    }
    static func activate(enabled:Bool,valid:Bool,live:Bool,miniOrPicture:Bool,navigating:Bool,
                         inAppMini:Bool,stop:Bool) -> Bool {
        enabled && valid && !live && !miniOrPicture && !navigating && (!inAppMini || stop)
    }
    static func visible(enabled:Bool,active:Bool,listenerPage:Bool,window:Bool,otherPlayer:Bool,
                        landscape:Bool,tablet:Bool,conflict:Bool) -> Bool {
        enabled && active && !listenerPage && !window && !otherPlayer &&
            (!landscape || tablet) && !conflict
    }
}
