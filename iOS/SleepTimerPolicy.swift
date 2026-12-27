// GPL-3.0 · SleepTimerFadePolicy: fade window, volume curve and wind-down messages.
import Foundation

enum SleepTimer {
    static let defaultFade = 12
    static let minFade = 3
    static let maxFade = 120
    static let presets = [5, 12, 20, 30]
    static let step = 0.2
    static let quickExtendMinutes = 15

    // PlayerSleepTimerSettings permits 0...24 hours and 0...59 minutes.
    static func custom(hours:Int,minutes:Int) -> Int? {
        guard (0...24).contains(hours),(0...59).contains(minutes) else { return nil }
        return hours * 60 + minutes
    }
    static func choices(_ presets:[Int],including minutes:Int?) -> [Int] {
        var result = Set(presets)
        if let minutes,minutes > 0 { result.insert(minutes) }
        return result.sorted()
    }

    // A timer can finish under the custom-duration picker while the app
    // sleeps. A stale confirmation must not consume the goodnight prompt or
    // overwrite a replacement timer, even when the current item is unchanged.
    struct Edit<Owner:Equatable>:Equatable {
        let owner:Owner
        let deadline:Date?
        let afterCurrent:Bool
        init?(owner:Owner?,deadline:Date?,afterCurrent:Bool,finished:Bool) {
            guard let owner,!finished else { return nil }
            self.owner = owner
            self.deadline = deadline
            self.afterCurrent = afterCurrent
        }
    }

    // SystemClock.elapsedRealtime includes sleep. Keep this instant through
    // video-to-listener handoff and source replacement; Date is for UI only.
    struct Countdown:Equatable,Sendable {
        let minutes:Int
        let end:ContinuousClock.Instant
        init?(minutes:Int,now:ContinuousClock.Instant = ContinuousClock().now) {
            guard (1...1499).contains(minutes) else { return nil }
            self.minutes = minutes
            end = now.advanced(by:.seconds(minutes * 60))
        }
        func remaining(at now:ContinuousClock.Instant = ContinuousClock().now) -> Double {
            let parts = now.duration(to:end).components
            return max(0,Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        }
        func gain(enabled:Bool,configured:Int,at now:ContinuousClock.Instant = ContinuousClock().now) -> Float {
            let left = remaining(at:now)
            guard left > 0 else { return 0 }
            // The window must not shrink with every tick. Otherwise elapsed
            // is always zero and the last seconds stay at full volume.
            let window = SleepTimer.fadeWindow(remaining:Double(minutes * 60),
                                               enabled:enabled,configured:configured)
            guard window > 0,left < window else { return 1 }
            return SleepTimer.fadeFactor(elapsed:window-left,total:window)
        }
    }
    struct ListenerTransfer:Sendable {
        let previous:UUID
        let scope:HistoryScope
        let key:String
        let play:Bool
        let countdown:Countdown?
        let target:Target?
        func accepts(player:UUID,scope current:HistoryScope,item:Media?) -> Bool {
            guard player != previous,current == scope,let item,item.key == key,
                  item.kind == .video,item.cid > 0 else { return false }
            return target == nil || target == Target(item)
        }
    }

    // PlaybackCompletionPolicy compares both identities. Keep a pending
    // target during metadata resolution, but never stop a different part.
    struct Target:Equatable,Sendable {
        let video:String
        let part:Int
        init?(_ item:Media?) {
            guard let item,item.kind == .video,!item.id.isEmpty else { return nil }
            video = item.bv.isEmpty ? item.id : item.bv
            part = item.cid
        }
        func keeps(_ next:Media?) -> Bool {
            guard let target = Target(next) else { return false }
            return video == target.video && (target.part <= 0 || target.part == part)
        }
    }

    // SleepTimerFinishedEvent. Only one action on the original player and
    // session may consume this event. A replay never starts implicitly.
    struct Finished:Identifiable,Equatable,Sendable {
        let id = UUID()
        let player:UUID
        let session:UUID
        let item:String
        let listening:Bool
        let afterCurrent:Bool
        let minutes:Int?
        let lateNight:Bool
        var message:String { SleepTimer.windDownMessage(afterCurrent:afterCurrent,lateNight:lateNight) }
        var repeatSetting:Int {
            if afterCurrent { return -1 }
            if let minutes,minutes > 0 { return minutes }
            return SleepTimer.quickExtendMinutes
        }
        var label:String { afterCurrent ? "再播一次当前内容" : "再播放 \(repeatSetting) 分钟" }
        var prompt:String {
            afterCurrent ? "是否再播一次，播完当前内容后停止？" : "是否按上次定时（\(repeatSetting) 分钟）再重复一次？"
        }
        func matches(player:UUID,session:UUID,item:String?) -> Bool {
            self.player == player && self.session == session && self.item == item
        }
    }

    // normalizeSleepTimerFadeDurationSec
    static func normalizeFade(_ seconds: Int) -> Int {
        min(maxFade, max(minFade, seconds))
    }

    // parseSleepTimerFadeDurationInput: only values inside the allowed range parse.
    static func parseFade(_ raw: String) -> Int? {
        let trimmed = raw.trimmed
        if trimmed.isEmpty { return nil }
        guard let value = Int(trimmed) else { return nil }
        return (minFade...maxFade).contains(value) ? value : nil
    }

    // resolveSleepTimerFadeWindowMs: never longer than what is left.
    static func fadeWindow(remaining: Double, enabled: Bool, configured: Int) -> Double {
        if !enabled || remaining <= 0 || configured <= 0 { return 0 }
        return min(remaining, Double(normalizeFade(configured)))
    }

    // resolveSleepTimerPostWakeDelayMs
    static func postWakeDelay(remaining: Double, window: Double) -> Double {
        max(0, remaining - max(0, window))
    }

    // computeSleepTimerFadeVolumeFactor: squared cosine, 1 at the start and 0 at the end.
    static func fadeFactor(elapsed: Double, total: Double) -> Float {
        if total <= 0 { return 0 }
        let progress = min(1, max(0, elapsed / total))
        let cosine = 0.5 * (1 + cos(Double.pi * progress))
        return Float(min(1, max(0, cosine * cosine)))
    }

    // isLateNightSleepSuggestionHour: 22:30 up to (not including) 05:00.
    static func isLateNight(hour: Int, minute: Int = 0) -> Bool {
        if !(0...23).contains(hour) || !(0...59).contains(minute) { return false }
        return hour > 22 || (hour == 22 && minute >= 30) || hour < 5
    }

    static func isLateNightNow(_ now: Date = Date()) -> Bool {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        return isLateNight(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    // resolveSleepTimerWindDownMessage
    static func windDownMessage(afterCurrent: Bool, lateNight: Bool) -> String {
        if lateNight && afterCurrent { return "本集已播完，晚安好梦" }
        if lateNight { return "晚安，今晚就先到这里啦" }
        if afterCurrent { return "当前内容已播完，已暂停播放" }
        return "定时结束，已轻柔暂停播放"
    }
}
