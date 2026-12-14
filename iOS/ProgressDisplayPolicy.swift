// GPL-3.0 · VideoProgressDisplayPolicy and WatchLaterProgressPolicy.
import Foundation

struct ProgressDisplay: Equatable, Sendable {
    var seconds: Int
    var fraction: Double
    var showBar: Bool
}

enum ProgressDisplayPolicy {
    // COMPLETED_PROGRESS_THRESHOLD
    static let completedThreshold = 0.95

    static func completed(_ seconds: Int, duration: Int) -> Bool {
        guard duration > 0 else { return false }
        return seconds >= max(1, Int(Double(duration) * completedThreshold))
    }

    // A -1 without a playback record is "no history", not "finished".
    static func normalizeServer(_ seconds: Int, duration: Int, viewedAt: Int) -> Int {
        if seconds == -1 { return viewedAt > 0 ? -1 : 0 }
        if duration <= 0 { return max(0, seconds) }
        if seconds <= 0 { return max(0, seconds) }
        let clamped = min(seconds, duration)
        return completed(clamped, duration: duration) ? -1 : clamped
    }

    static func normalizeLocal(_ milliseconds: Int, duration: Int) -> Int {
        if duration <= 0 { return 0 }
        let seconds = milliseconds / 1000
        if seconds <= 0 { return 0 }
        let clamped = min(seconds, duration)
        return completed(clamped, duration: duration) ? -1 : clamped
    }

    // resolveVideoDisplayProgressState: the cloud record wins whenever it exists.
    static func resolve(server: Int, duration: Int, localMs: Int = 0, viewedAt: Int = 0) -> ProgressDisplay {
        let normalizedServer = normalizeServer(server, duration: duration, viewedAt: viewedAt)
        let normalizedLocal = normalizeLocal(localMs, duration: duration)
        let seconds: Int
        if viewedAt > 0 {
            seconds = normalizedServer
        } else if normalizedServer == -1 || normalizedLocal == -1 {
            seconds = -1
        } else {
            seconds = max(max(0, normalizedServer), max(0, normalizedLocal))
        }
        let fraction: Double
        if duration <= 0 {
            fraction = 0
        } else if seconds == -1 {
            fraction = 1
        } else if seconds <= 0 {
            fraction = 0
        } else {
            fraction = min(1, max(0, Double(seconds) / Double(duration)))
        }
        let showBar = duration > 0 && (seconds == -1 || seconds > 0)
        return ProgressDisplay(seconds: seconds, fraction: fraction, showBar: showBar)
    }

    // WatchLaterProgressPolicy: a finished watch-later row keeps no bar.
    static func watchLater(progress: Int, duration: Int, viewed: Bool) -> ProgressDisplay {
        let seconds = viewed ? -1 : max(0, progress)
        let fraction = duration > 0 ? min(1, max(0, Double(max(0, progress)) / Double(duration))) : 0
        return ProgressDisplay(seconds: seconds, fraction: fraction,
                               showBar: duration > 0 && progress > 0)
    }

    // resolveHistoryProgressLabel
    static func historyLabel(_ progress: Int, duration: Int) -> String {
        if progress == -1 { return "已看完" }
        if duration <= 0 { return "已看" }
        if progress <= 0 { return Format.clock(duration) }
        return Format.clock(progress) + "/" + Format.clock(duration)
    }
}
