// GPL-3.0 · TimedDanmakuWindow / AdvancedDanmakuOverlay.
// All times here are seconds on the AVPlayer clock. A backward seek or a gap
// over one second restarts at the first prefix that could still be on screen.
import Foundation

final class TimedDanmakuWindow<Item:Sendable>:@unchecked Sendable {
    private struct Entry {
        let start,end:Double
        let item:Item
    }
    private let rows:[Entry]
    private let prefixEnd:[Double]
    // A Canvas may render on another thread. The lock covers every cursor
    // field and the snapshot. No drawing or client code runs under the lock.
    private let lock = NSLock()
    private var last:Double?
    private var cursor = 0
    private var live:[Int] = []
    private var visible:[Item] = []

    init(_ items:[Item],timing:(Item) -> (Double,Double)) {
        var staged:[Entry] = []
        staged.reserveCapacity(items.count)
        var sorted = true
        for item in items {
            let (start,end) = timing(item)
            guard start.isFinite,end.isFinite,end >= start else { continue }
            if let previous = staged.last,previous.start > start { sorted = false }
            staged.append(Entry(start:start,end:end,item:item))
        }
        if !sorted { staged.sort { $0.start < $1.start } }
        var bound = -Double.infinity
        prefixEnd = staged.map { bound = max(bound,$0.end); return bound }
        rows = staged
    }
    var count:Int { rows.count }

    // ByteDanceDanmakuEngine.replaceWindow clears active draw items and trims
    // its pool. Our equivalent scratch arrays share the sampling lock. A late
    // read of this window must still be able to restart at the requested time.
    func trimCache() {
        lock.withLock {
            live = []
            visible = []
            last = nil
            cursor = 0
        }
    }
    var nextStart:Double? { lock.withLock { cursor < rows.count ? rows[cursor].start : nil } }

    typealias Frame = (items:[Item],next:Double?)
    func active(at time:Double) -> [Item] { sample(at:time).items }

    // Snapshot both values together. Another render may seek the shared
    // window before Canvas asks the display link to schedule its next wake.
    func sample(at time:Double) -> Frame {
        guard time.isFinite,!rows.isEmpty else { return ([],nil) }
        return lock.withLock {
            let previous = last
            last = time
            if let previous,time >= previous,time-previous <= 1 {
                let before = live.count
                live.removeAll { rows[$0].end < time }
                if live.count == before && (cursor == rows.count || rows[cursor].start > time) {
                    return (visible,cursor < rows.count ? rows[cursor].start : nil)
                }
            } else {
                live.removeAll(keepingCapacity:true)
                var lo = 0,hi = prefixEnd.count
                while lo < hi {
                    let mid = lo+(hi-lo)/2
                    if prefixEnd[mid] < time { lo = mid+1 } else { hi = mid }
                }
                cursor = lo
            }
            while cursor < rows.count,rows[cursor].start <= time {
                if rows[cursor].end >= time { live.append(cursor) }
                cursor += 1
            }
            visible = live.map { rows[$0].item }
            return (visible,cursor < rows.count ? rows[cursor].start : nil)
        }
    }
}
