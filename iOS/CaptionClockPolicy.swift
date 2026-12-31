// GPL-3.0 · PlaybackPositionTimeline.kt, SubtitlePositionTimeline.kt and BiliSubtitlePolicy.kt.
import Foundation

struct CaptionClockPolicy:Sendable {
    // PiliSubtitleTools.showTiming stores a signed integer number of
    // milliseconds. Never add fractional seconds to a previous slider value.
    enum Adjustment:Sendable {
        case earlier,reset,later
        static let range = -60_000...60_000
        static func milliseconds(_ seconds:Double) -> Int {
            guard seconds.isFinite else { return 0 }
            return Int((min(60,max(-60,seconds))*1000).rounded())
        }
        static func seconds(_ ms:Double) -> Double {
            guard ms.isFinite else { return 0 }
            return min(Double(range.upperBound),max(Double(range.lowerBound),ms.rounded()))/1000
        }
        func apply(_ seconds:Double) -> Double {
            let ms = Self.milliseconds(seconds)
            switch self {
            case .earlier: return Self.seconds(Double(ms-100))
            case .later: return Self.seconds(Double(ms+100))
            case .reset: return 0
            }
        }
    }
    static let holdMS = 280
    static let intervalMS = 100
    // The presentation can move between windows without changing the
    // subtitle document. Keep cue ownership separate from clock samples.
    struct Part:Equatable,Sendable {
        let key,bv:String
        let cid:Int
        init(_ item:Media) {
            key = item.key
            bv = item.bv
            cid = item.cid
        }
    }
    struct Surface:Equatable,Sendable {
        let output:UUID
        let full,portrait,active,frame:Bool
    }
    private let boundaries:[Int]
    init(_ values:[Int]) { boundaries = Set(values).sorted() }
    // Store unshifted media times. Moving the offset slider only changes
    // the query position, not the sorted index of a long subtitle file.
    init(primary:[Subtitle],secondary:[Subtitle],words:Bool) {
        var values = Set<Int>()
        for rows in [primary,secondary] {
            for cue in rows {
                if Task.isCancelled { boundaries = []; return }
                guard cue.end >= cue.start,let start = Self.boundary(cue.start),
                      let end = Self.boundary(cue.end) else { continue }
                values.insert(start)
                // The final millisecond still belongs to the cue. The
                // portrait, ordinary and extension renderers share this hold.
                values.insert(end + Self.holdMS + 1)
                if words,let spans = cue.words {
                    for span in spans {
                        guard span.end > span.start,let first = Self.boundary(span.start),
                              let last = Self.boundary(span.end) else { continue }
                        // Existing iOS word highlighting uses [start, end).
                        values.insert(first)
                        values.insert(last)
                    }
                }
            }
        }
        boundaries = values.sorted()
    }
    // Media3 uses integer milliseconds for both the playback position
    // and parsed cues. Correct only binary representation error at an
    // exact millisecond (e.g. 1.001 s), not an actual early wake.
    static func boundary(_ seconds:Double) -> Int? {
        guard seconds.isFinite,abs(seconds) <= Double(Int.max/4096) else { return nil }
        let value = seconds*1000
        let nearest = value.rounded()
        return Int(exactly:abs(value-nearest) <= value.ulp ? nearest : value.rounded(.down))
    }
    private static func shiftMS(_ offset:Double) -> Int? {
        guard offset.isFinite,abs(offset) <= Double(Int.max/4096) else { return nil }
        return Int(exactly:(offset*1000).rounded())
    }
    // subtitlePositionForOffset subtracts the signed offset once, after
    // converting media time. Floating subtraction can lose the first
    // millisecond of a paused cue or word (0.3 - 0.1 versus 0.2).
    static func position(_ seconds:Double,offset:Double) -> Int? {
        guard seconds >= 0,let media = boundary(seconds),let shift = shiftMS(offset) else { return nil }
        return media-shift
    }
    // Invert the same transform for a tap on the transcript. An early
    // cue may already be visible at zero. Do not seek to the film's end
    // when an offset moved the entire line past the playable interval.
    static func target(_ cue:Subtitle,offset:Double,duration:Double) -> Double? {
        guard duration.isFinite,duration > 0,cue.start >= 0,cue.end >= cue.start,
              let start = boundary(cue.start),let end = boundary(cue.end),let shift = shiftMS(offset),
              end+shift+holdMS >= 0 else { return nil }
        let seconds = Double(max(0,start+shift))/1000
        return seconds < duration ? seconds : nil
    }
    func next(after position:Int) -> Int? {
        var lower = 0,upper = boundaries.count
        while lower < upper {
            let middle = lower + (upper-lower)/2
            if boundaries[middle] <= position { lower = middle+1 }
            else { upper = middle }
        }
        return lower < boundaries.count ? boundaries[lower] : nil
    }
    func delay(position:Int,speed:Double) -> Int {
        guard speed.isFinite,speed > 0,let boundary = next(after:position) else { return Self.intervalMS }
        let wait = (Double(boundary)-Double(position))/speed
        return Int(min(Double(Self.intervalMS),max(1,ceil(wait))))
    }
    func delay(seconds:Double,offset:Double,speed:Double) -> Int {
        // Round down so a wake just before a cue schedules the last
        // millisecond instead of skipping over that cue until the next tick.
        guard let position = Self.position(seconds,offset:offset) else {
            return Self.intervalMS
        }
        return delay(position:position,speed:speed)
    }
}
