// GPL-3.0 · SleepTimerFadePolicy: fade window, volume curve and wind-down messages.
import Foundation

enum SleepTimer {
    static let defaultFade = 12
    static let minFade = 3
    static let maxFade = 120
    static let presets = [5, 12, 20, 30]
    static let step = 0.2
    static let quickExtendMinutes = 15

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
