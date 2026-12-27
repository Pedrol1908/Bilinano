// GPL-3.0 · PlaybackReleaseScheduler.kt and VideoPlayerState.kt.
import Foundation

enum PlaybackReleasePolicy {
    static let quiet = 120
    static func delay(elapsed:Int,sinceDraw:Int,interacting:Bool) -> Int {
        let ceiling = interacting ? 1500 : 600
        let left = ceiling - min(ceiling,max(0,elapsed))
        if interacting { return min(left,quiet) }
        return min(left,max(0,quiet-max(0,sinceDraw)))
    }
}
