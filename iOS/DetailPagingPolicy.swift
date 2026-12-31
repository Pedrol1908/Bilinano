// GPL-3.0 · VerticalPriorityPagerGesture, VideoContentSection and TabletVideoLayout (710).
import Foundation

enum DetailPagingPolicy {
    static let slop:CGFloat = 10
    enum Direction:Equatable { case pending,horizontal,vertical }
    static func direction(x:CGFloat,y:CGFloat) -> Direction {
        guard x.isFinite,y.isFinite else { return .vertical }
        let distance = hypot(x,y)
        if distance < slop { return .pending }
        if abs(x) >= abs(y)*1.5 { return abs(x) >= slop ? .horizontal : .pending }
        return distance < slop*1.5 ? .pending : .vertical
    }
    // FreeDragReturn uses a looser horizontal angle than the pager. Once
    // paging classified this as a diagonal scroll, do not steal it for Back.
    static func yieldsReturn(x:CGFloat,y:CGFloat) -> Bool {
        abs(x) >= abs(y)*1.1 && direction(x:x,y:y) == .vertical
    }
    static func tabs(_ mode:LargeScreenDetailPolicy.Mode,related:Bool,comments:Bool,commentsFirst:Bool,
                     additional:[Int]) -> [Int] {
        var result = mode.hasIntroTab ? [0] : []
        if related && mode.separateFeed && !commentsFirst { result.append(3) }
        if comments { result.append(1) }
        if related && mode.separateFeed && commentsFirst { result.append(3) }
        if mode.side { result.append(contentsOf:additional) }
        result.append(2)
        return result
    }
    struct Region:Equatable {
        let owner:String
        let mode:LargeScreenDetailPolicy.Mode
        let host:CGRect
        let width:CGFloat
        let rtl,theater:Bool
        let tabs:[Int]
        let selected:Int
        func allows(_ point:CGPoint,blocked:[CGRect]) -> Bool {
            guard host.contains(point),width.isFinite,width > 1,!owner.isEmpty,
                  tabs.count > 1,tabs.contains(selected),Set(tabs).count == tabs.count else { return false }
            let leading = rtl ? host.maxX-point.x : point.x-host.minX
            return leading >= 24 && !blocked.contains(where:{ !$0.isEmpty && $0.contains(point) })
        }
        func adjacent(_ translation:CGFloat) -> Int? {
            guard translation.isFinite,translation != 0,let index = tabs.firstIndex(of:selected) else { return nil }
            let next = index + ((translation < 0) != rtl ? 1 : -1)
            return tabs.indices.contains(next) ? tabs[next] : nil
        }
        func destination(distance:CGFloat,velocity:CGFloat) -> Int? {
            guard width.isFinite,width > 1,distance.isFinite,velocity.isFinite else { return nil }
            if abs(velocity) >= 300 {
                // A fast reversal is a cancellation, not a request to skip
                // past the original tab into the one on the opposite side.
                if distance != 0 && distance.sign != velocity.sign { return nil }
                return adjacent(velocity)
            }
            guard abs(distance) >= min(96,width*0.2) else { return nil }
            return adjacent(distance)
        }
    }
    enum Decision:Equatable { case wait,claim,yield }
    struct Track {
        let region:Region
        let down:CGPoint
        private(set) var distance:CGFloat = 0
        private(set) var active = false
        private var samples:[(x:CGFloat,time:TimeInterval)]
        init?(region:Region,down:CGPoint,time:TimeInterval,blocked:[CGRect]) {
            guard time.isFinite,region.allows(down,blocked:blocked) else { return nil }
            self.region = region
            self.down = down
            samples = [(down.x,time)]
        }
        mutating func move(_ point:CGPoint,time:TimeInterval,current:Region?) -> Decision {
            guard current == region,point.x.isFinite,point.y.isFinite,time.isFinite,
                  let previous = samples.last,previous.time <= time else { return .yield }
            samples.removeAll { time-$0.time > 0.10 }
            if samples.last?.time == time { samples.removeLast() }
            samples.append((point.x,time))
            let dx = point.x-down.x
            if !active {
                switch DetailPagingPolicy.direction(x:dx,y:point.y-down.y) {
                case .pending:return .wait
                case .vertical:return .yield
                case .horizontal:
                    guard region.adjacent(dx) != nil else { return .yield }
                    active = true
                }
            }
            let moved = max(0,abs(dx)-DetailPagingPolicy.slop)
            distance = dx < 0 ? -moved : moved
            return .claim
        }
        func destination(current:Region?) -> Int? {
            guard active,region == current,let oldest = samples.first,let newest = samples.last else { return nil }
            let time = newest.time-oldest.time
            let velocity = time > 0.001 ? (newest.x-oldest.x)/CGFloat(time) : 0
            return region.destination(distance:distance,velocity:velocity)
        }
    }
}
