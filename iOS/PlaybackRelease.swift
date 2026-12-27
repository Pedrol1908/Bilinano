// GPL-3.0 · PlaybackReleaseScheduler, VideoPlayerState, HomeFeedCoverPreload.
import AVFoundation
import UIKit

// A queue belongs to one Library. It owns at most one outgoing pair and no
// view, Transport or user session. These players cannot be reused by install().
@MainActor final class PlaybackRelease {
    private var held:[AVPlayer] = []
    private var work:Task<Void,Never>?
    private var token:UUID?
    private var feeds = Set<UUID>()
    private var lastActivity:TimeInterval = 0
    func scrolling(_ id:UUID,active:Bool) {
        if active { feeds.insert(id) } else { feeds.remove(id) }
        activity()
    }
    func activity() {
        if token != nil { lastActivity = ProcessInfo.processInfo.systemUptime }
    }
    func take(_ players:[AVPlayer]) {
        flush()
        let start = ProcessInfo.processInfo.systemUptime
        lastActivity = start
        let id = UUID()
        token = id
        held = players
        work = Task { @MainActor [weak self] in
            var wait = PlaybackReleasePolicy.quiet
            repeat {
                do { try await Task.sleep(for:.milliseconds(wait)) } catch { return }
                guard let self,self.token == id,!Task.isCancelled else { return }
                let now = ProcessInfo.processInfo.systemUptime
                wait = PlaybackReleasePolicy.delay(elapsed:Int((now-start)*1000),
                    sinceDraw:Int((now-self.lastActivity)*1000),interacting:!self.feeds.isEmpty)
                if wait == 0 || UIApplication.shared.applicationState != .active {
                    self.flush()
                    return
                }
            } while !Task.isCancelled
        }
    }
    func flush() {
        token = nil
        work?.cancel()
        work = nil
        let retired = held
        held.removeAll()
        for player in retired {
            player.pause()
            player.replaceCurrentItem(with:nil)
        }
    }
}
