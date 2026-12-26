// GPL-3.0 · VideoTriplePressState and TriplePressHapticPolicy.
import Foundation

struct VideoTripleHoldPolicy {
    static let hold = 0.9
    static let reverse = 0.18
    static let secondPulse = 0.065
    static let marks = [0.16,0.34,0.51,0.67,0.81,0.91]
    enum Cue:Equatable {
        case low,medium,high,completed
    }
    private var last = -1
    private(set) var completed = false
    static func intensity(_ progress:Double) -> Double {
        0.66 + 0.34 * (progress.isFinite ? min(1,max(0,progress)) : 0)
    }
    mutating func sample(_ progress:Double) -> Cue? {
        guard !completed,progress.isFinite else { return nil }
        if progress >= 1 { completed = true; return .completed }
        guard let index = Self.marks.lastIndex(where:{ $0 <= progress }),index > last else { return nil }
        last = index
        return progress < 0.45 ? .low : (progress < 0.75 ? .medium : .high)
    }
}
