// GPL-3.0 · VideoAbLoopPolicy: A/B loop points with a 500 ms minimum span.
import Foundation

struct AbLoop: Equatable, Sendable {
    var aMs: Int?
    var bMs: Int?

    // isActive: both points exist and the span is at least 500 ms.
    var isActive: Bool {
        guard let a = aMs, let b = bMs, a >= 0, b >= a else { return false }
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

    // VideoAbLoopPolicy uses the current decoder position, not the periodic
    // UI label. A seek in flight belongs to the new destination already.
    static func point(actual:Double,displayed:Double,seeking:Bool) -> Int? {
        let time = seeking || !actual.isFinite || actual < 0 ? displayed : actual
        guard time.isFinite,time >= 0 else { return nil }
        let value = time * 1000
        guard value.isFinite else { return nil }
        let nearest = value.rounded()
        return Int(exactly:abs(value-nearest) <= value.ulp ? nearest : value.rounded(.down))
    }

    enum Boundary:Equatable {
        case none,ignoreEnd,waitForFinger,rewind(Double)
    }
    // VideoAbLoopPolicy checks B while playing and also handles STATE_ENDED.
    // The latter can arrive after a new seek or even after the loop restarted.
    // Only the actual end of this item may replace a missed periodic check.
    static func boundary(_ loop:AbLoop,position:Double,duration:Double,ended:Bool,
                         playing:Bool,scrubbing:Bool,pending:Double?) -> Boundary {
        guard loop.isActive,let a = loop.aMs,let b = loop.bMs else { return .none }
        let start = Double(a) / 1000
        let known = duration.isFinite && duration > 0
        guard !known || start < duration else { return .none }
        if ended {
            let tail = known ? duration - min(0.05,duration/2) : Double(b) / 1000
            guard playing,position.isFinite,position >= tail,
                  pending.map({ $0.isFinite && $0 >= tail }) ?? true else { return .ignoreEnd }
            if scrubbing { return .waitForFinger }
        } else {
            guard playing,!scrubbing,pending == nil,position.isFinite,
                  position >= Double(b) / 1000 else { return .none }
        }
        return .rewind(start)
    }

    struct DeferredEnd:Equatable {
        let pair:UUID
        let seek:UInt
        let loop:AbLoop
        func accepts(pair:UUID,seek:UInt,loop:AbLoop) -> Bool {
            self.pair == pair && self.seek == seek && self.loop == loop && loop.isActive
        }
    }

    // AVPlayer can report .paused at its natural end before delivering
    // didPlayToEndTime. Do not mistake that observation for a user Pause.
    // Explicit pause() clears the intent and the deferred event directly.
    static func holdingEnd(_ loop:AbLoop,position:Double,duration:Double,deferred:Bool) -> Bool {
        guard loop.isActive else { return false }
        if deferred { return true }
        guard duration.isFinite,duration > 0,position.isFinite else { return false }
        return position >= duration - min(1.0/600,duration/2)
    }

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
        let nextB = loop.bMs.flatMap { $0 >= point && $0 - point >= minSpanMs ? $0 : nil }
        return AbLoop(aMs: point, bMs: nextB)
    }

    // setAbLoopPointB swaps the points when the new one lands before A.
    static func setB(_ loop: AbLoop, positionMs: Int, durationMs: Int) -> AbLoop {
        let point = clamp(positionMs, durationMs: durationMs)
        let start = max(0,loop.aMs ?? 0)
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
