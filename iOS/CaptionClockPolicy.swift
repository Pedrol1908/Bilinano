// GPL-3.0 · PlaybackPositionTimeline.kt, SubtitlePositionTimeline.kt and BiliSubtitlePolicy.kt.
import Foundation

struct CaptionClockPolicy:Sendable {
    static let holdMS = 280
    static let intervalMS = 100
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
    private static func boundary(_ seconds:Double) -> Int? {
        guard seconds.isFinite,abs(seconds) <= Double(Int.max/4096) else { return nil }
        return Int(exactly:(seconds*1000).rounded())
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
        guard let position = Int(exactly:((seconds-offset)*1000).rounded(.down)) else {
            return Self.intervalMS
        }
        return delay(position:position,speed:speed)
    }
}
