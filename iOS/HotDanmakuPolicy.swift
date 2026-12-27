// GPL-3.0 · HotDanmakuPolicy, DanmakuConfig, DanmakuManager (BiliPai 697).
import Foundation

enum HotDanmakuPolicy {
    static let preference = "dmHotBar"
    enum Action:Equatable,Sendable { case like,repeatText }

    struct Counter:Identifiable,Equatable,Sendable {
        let id:String
        let target:Int
        let left,centerY,width:Double
    }
    struct CountMotion:Equatable,Sendable {
        struct Pose:Equatable,Sendable {
            let count:Int
            var scale = 1.0
            var blur = 0.0
        }
        let start:Pose
        let target:Int
        let began:Double
        let reveal:Bool
        var lifetime:Double { reveal ? 0.9 : 0.68 }
        init(target:Int,now:Double,previous:Self? = nil) {
            self.target = max(0,target)
            began = now.isFinite ? now : 0
            start = previous?.pose(now) ?? Pose(count:0)
            // A vote racing the initial roll continues the reveal from the
            // visible integer. Only a completed reveal unlocks the short pulse.
            if let previous {
                reveal = previous.reveal && began < previous.began + 0.9
            } else { reveal = true }
        }
        private static func curve(_ x:Double,_ x1:Double,_ y1:Double,_ x2:Double,_ y2:Double) -> Double {
            guard x > 0 else { return 0 }
            guard x < 1 else { return 1 }
            func cubic(_ t:Double,_ a:Double,_ b:Double) -> Double {
                let v = 1-t
                return 3*v*v*t*a + 3*v*t*t*b + t*t*t
            }
            var low = 0.0,high = 1.0
            for _ in 0..<14 {
                let t = (low+high)/2
                if cubic(t,x1,x2) < x { low = t } else { high = t }
            }
            return cubic((low+high)/2,y1,y2)
        }
        func pose(_ time:Double) -> Pose {
            guard time.isFinite,time < began+lifetime else { return Pose(count:target) }
            let elapsed = max(0,time-began)
            if elapsed == 0 { return start }
            let fraction = reveal ? min(1,elapsed/0.9) : Self.curve(elapsed/0.18,0.22,1,0.36,1)
            let lower = min(start.count,target),upper = max(start.count,target)
            let raw = Double(start.count) + (Double(target)-Double(start.count))*fraction
            let value = fraction >= 1 ? target : min(upper,max(lower,Int(exactly:raw.rounded()) ?? upper))
            guard !reveal else { return Pose(count:value) }
            let scale,blur:Double
            if elapsed < 0.08 {
                let rise = Self.curve(elapsed/0.08,0.4,0,0.2,1)
                scale = start.scale+(1.15-start.scale)*rise
                blur = start.blur+(1.5-start.blur)*rise
            } else {
                // Medium-bouncy return with unit mass, stiffness 400 and
                // damping ratio 0.5. The available width includes 1.15x.
                let t = elapsed-0.08
                let omega = sqrt(300.0)
                scale = 1+0.15*exp(-10*t)*(cos(omega*t)+10/omega*sin(omega*t))
                blur = 1.5*(1-Self.curve(t/0.18,0.22,1,0.36,1))
            }
            let radius = blur <= 0.03 ? 0 : Double(min(6,max(1,Int(blur*4))))*0.25
            return Pose(count:value,scale:scale,blur:radius)
        }
    }

    struct Hit:Equatable,Sendable {
        let rect:CGRect
        let row:Bullet
        let action:Action
    }
    struct Width:Sendable {
        let label,count:Double
        var total:Double { label + count + 20 + 4 + 36 + 2 }
    }
    struct Entry:Sendable {
        let row:Bullet
        let width:Width
    }
    struct Layout:Sendable {
        let entries:[Entry]
        func hides(_ row:Bullet) -> Bool {
            // ByteDanceDanmakuEngine uses mergedOriginalText here. The
            // highest-voted DMID may differ from the first ID of a batch.
            let text = row.duplicateCount > 1 ? row.rawText : row.text
            return entries.contains { $0.row.id == row.id || $0.row.text == text }
        }
    }
    static func slot(enabled:Bool,height:Double,lineHeight:Double,minimum:Double = 30) -> Double {
        guard enabled,height.isFinite,height > 0 else { return 0 }
        return min(height,max(0,lineHeight.isFinite ? lineHeight : 0,minimum.isFinite ? minimum : 0))
    }

    // Reserve the next digit before the user votes, with saturation for bad
    // server counters. A merged total and a per-DMID vote have different bases.
    static func increment(_ value:Int) -> Int { min(Int.max-1,max(0,value))+1 }
    static func count(_ row:Bullet,vote:DanmakuVote?) -> Int {
        guard let vote else { return row.likes }
        if row.duplicateCount <= 1 { return vote.count }
        return vote.liked ? increment(row.likes) : row.likes
    }

    static func fit(_ ranked:[Bullet],available:Double,gap:Double = 4,
                    measure:(Bullet) -> Width) -> Layout {
        guard available.isFinite,available > 0 else { return Layout(entries:[]) }
        // Keep the three shortest complete rows. Equal widths preserve the
        // original rank, and the two outer gaps count towards the fit too.
        var chosen:[Entry] = []
        for row in ranked {
            let width = measure(row)
            guard width.total.isFinite,width.label > 0,width.count > 0,width.total <= available else { continue }
            let index = chosen.firstIndex { width.total < $0.width.total } ?? chosen.count
            if index < 3 {
                chosen.insert(Entry(row:row,width:width),at:index)
                if chosen.count > 3 { chosen.removeLast() }
            }
        }
        while chosen.count > 1 {
            let occupied = chosen.reduce(0.0) { $0 + $1.width.total }
            if occupied + Double(chosen.count+1)*max(0,gap) <= available { break }
            chosen.removeLast()
        }
        return Layout(entries:chosen)
    }

    final class Index:@unchecked Sendable {
        private struct Candidate:Sendable {
            let row:Bullet
            let ms,id,ordinal:Int
        }
        private let candidates:[Candidate]
        private let lock = NSLock()
        private struct Cached {
            let range:Range<Int>
            let width:Double
            let voteRevision:UInt
            let layout:Layout
        }
        private var cached:Cached?

        init(_ filtered:[Bullet]) {
            let indexed:[Candidate] = filtered.enumerated().compactMap { index,row in
                guard row.likes >= 10,!row.special,!row.text.trimmed.isEmpty,
                      let id = Int(row.id),id > 0,String(id) == row.id,row.start >= 0,
                      let ms = Int(exactly:(row.start*1000).rounded()) else { return nil }
                return Candidate(row:row,ms:ms,id:id,ordinal:index)
            }
            candidates = indexed.sorted { $0.ms < $1.ms }
        }
        private func boundary(_ ms:Int,after:Bool) -> Int {
            var low = 0,high = candidates.count
            while low < high {
                let mid = low + (high-low)/2
                let time = candidates[mid].ms
                if time < ms || (after && time == ms) { low = mid+1 }
                else { high = mid }
            }
            return low
        }
        private func range(_ ms:Int) -> Range<Int> {
            let end = max(0,ms)
            return boundary(max(0,end-15000),after:false)..<boundary(end,after:true)
        }
        private func ranked(_ range:Range<Int>) -> [Bullet] {
            let order = candidates[range].sorted { lhs,rhs in
                if lhs.row.likes != rhs.row.likes { return lhs.row.likes > rhs.row.likes }
                if lhs.id != rhs.id { return lhs.id < rhs.id }
                return lhs.ordinal < rhs.ordinal
            }
            var ids = Set<Int>(),texts = Set<String>()
            return order.compactMap {
                guard ids.insert($0.id).inserted,texts.insert($0.row.text).inserted else { return nil }
                return $0.row
            }
        }
        func select(ms:Int) -> [Bullet] { ranked(range(ms)) }
        func next(after time:Double) -> Double? {
            guard let ms = Int(exactly:(time*1000).rounded()) else { return nil }
            let next = boundary(ms,after:true)
            return next < candidates.count ? candidates[next].row.start : nil
        }

        // The canvas may run every display tick. Sorting and glyph measurement
        // only run when membership, width, or a confirmed vote changes.
        func layout(ms:Int,width:Double,voteRevision:UInt,measure:(Bullet) -> Width) -> Layout {
            let window = range(ms)
            if window.isEmpty { return Layout(entries:[]) }
            if let hit = lock.withLock({ cached }),hit.range == window,
               hit.width == width,hit.voteRevision == voteRevision { return hit.layout }
            let layout = HotDanmakuPolicy.fit(ranked(window),available:width,measure:measure)
            lock.withLock { cached = Cached(range:window,width:width,voteRevision:voteRevision,layout:layout) }
            return layout
        }
    }
}
