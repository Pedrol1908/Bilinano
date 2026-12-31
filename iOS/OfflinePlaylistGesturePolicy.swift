// GPL-3.0 · BiliPai 710 OfflineVideoPlayerScreen.kt, episode sheet gesture.
import Foundation

enum OfflinePlaylistGesturePolicy {
    static let key = "fullscreen_swipe_up_more_enabled"

    struct Owner:Equatable {
        let key:String
        let output:UUID
        let seek:UInt
        let size:CGSize
    }

    enum Decision { case wait, yield, open }

    struct Track {
        let owner:Owner
        private let down:CGPoint
        private var finished = false

        init?(owner:Owner,down:CGPoint) {
            let size = owner.size
            guard !owner.key.isEmpty,size.width.isFinite,size.height.isFinite,
                  size.width > 0,size.height > 24,down.x >= 0,down.x < size.width,down.y >= 0,
                  abs(down.x-size.width/2) <= 160,
                  down.y >= size.height-56,down.y < size.height-24 else { return nil }
            self.owner = owner
            self.down = down
        }

        // Only a still-pressed MOVE can claim the gesture. The first
        // diagonal sample does not end a swipe which then turns upward.
        mutating func move(_ point:CGPoint,current:Owner?,contacts:Int,pressed:Bool,consumed:Bool) -> Decision {
            guard !finished,current == owner,contacts == 1,pressed,!consumed,
                  point.x.isFinite,point.y.isFinite else {
                finished = true
                return .yield
            }
            let rise = down.y-point.y
            guard rise > 20,rise > abs(point.x-down.x) else { return .wait }
            finished = true
            return .open
        }
    }
}
