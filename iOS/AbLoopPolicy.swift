// GPL-3.0 · VideoAbLoopPolicy: A/B loop points with a 500 ms minimum span.
import Foundation

struct AbLoop: Equatable, Sendable {
    var aMs: Int?
    var bMs: Int?

    // isActive: both points exist and the span is at least 500 ms.
    var isActive: Bool {
        guard let a = aMs, let b = bMs else { return false }
        return b - a >= AbLoopPolicy.minSpanMs
    }

    var hasAnyPoint: Bool { aMs != nil || bMs != nil }

    func shouldLoopBack(_ positionMs: Int) -> Bool {
        guard let b = bMs else { return false }
        return isActive && positionMs >= b
    }
}

enum AbLoopPolicy {
    static let minSpanMs = 500

    // A refreshed item may be shorter (preview, changed source). Keep a
    // valid A on its own, but never manufacture a new B by clamping it.
    static func restored(_ loop:AbLoop,duration:Double) -> AbLoop {
        guard let a = loop.aMs,a >= 0,duration.isFinite,duration > 0,
              Double(a) / 1000 < duration else { return AbLoop() }
        guard let b = loop.bMs,b >= a,b - a >= minSpanMs,Double(b) / 1000 <= duration
        else { return AbLoop(aMs:a) }
        return loop
    }

    // clampAbLoopPosition: never negative, never past the duration.
    static func clamp(_ positionMs: Int, durationMs: Int) -> Int {
        let safe = max(0, positionMs)
        return durationMs > 0 ? min(safe, durationMs) : safe
    }

    // setAbLoopPointA keeps B only when the span still holds.
    static func setA(_ loop: AbLoop, positionMs: Int, durationMs: Int) -> AbLoop {
        let point = clamp(positionMs, durationMs: durationMs)
        let nextB = loop.bMs.flatMap { $0 - point >= minSpanMs ? $0 : nil }
        return AbLoop(aMs: point, bMs: nextB)
    }

    // setAbLoopPointB swaps the points when the new one lands before A.
    static func setB(_ loop: AbLoop, positionMs: Int, durationMs: Int) -> AbLoop {
        let point = clamp(positionMs, durationMs: durationMs)
        let start = loop.aMs ?? 0
        if point - start >= minSpanMs { return AbLoop(aMs: start, bMs: point) }
        if start - point >= minSpanMs { return AbLoop(aMs: point, bMs: start) }
        return loop
    }

    // formatAbLoopTime: whole seconds through the shared duration formatter.
    static func time(_ positionMs: Int) -> String { Format.clock(max(0, positionMs) / 1000) }

    static func summary(_ loop: AbLoop) -> String {
        if let a = loop.aMs, let b = loop.bMs { return time(a) + " - " + time(b) }
        if let a = loop.aMs { return "已设 A " + time(a) }
        if let b = loop.bMs { return "已设 B " + time(b) }
        return "未开启"
    }

    // resolveAbLoopProgressFractions: 0...1 fractions for a progress bar.
    static func progress(_ loop: AbLoop, durationMs: Int) -> (start: Double?, end: Double?) {
        guard durationMs > 0 else { return (nil, nil) }
        let start = loop.aMs.map { min(max(Double($0) / Double(durationMs), 0), 1) }
        let end = loop.bMs.map { min(max(Double($0) / Double(durationMs), 0), 1) }
        return (start, end)
    }
}
