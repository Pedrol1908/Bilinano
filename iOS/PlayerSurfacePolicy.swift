// GPL-3.0 · VideoshotData, PlayerControlsAutoHide and PortraitPlayerCollapseMode
import Foundation

struct PlayerShots: Sendable {
    struct Frame: Hashable, Sendable {
        let url: URL
        let x, y, width, height: Int
        let columns, rows: Int
    }
    let columns, rows, width, height: Int
    let images: [String]
    let timeline: [Double]
    let duration: Double

    init?(_ data: Wire, duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        let row = data.payload
        columns = row["img_x_len"].exists ? row["img_x_len"].int : 10
        rows = row["img_y_len"].exists ? row["img_y_len"].int : 10
        width = row["img_x_size"].exists ? row["img_x_size"].int : 160
        height = row["img_y_size"].exists ? row["img_y_size"].int : 90
        images = row["image"].list.map(\.text)
        guard (1...100).contains(columns), (1...100).contains(rows),
              (1...2048).contains(width), (1...2048).contains(height),
              columns * width <= 8192, rows * height <= 8192,
              !images.isEmpty, images.count <= 4096 else { return nil }
        let raw = row["index"].list.map { max(0, $0.real) }
        guard raw.count <= 500_000, raw.allSatisfy(\.isFinite),
              zip(raw, raw.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else { return nil }
        // Android accepts milliseconds or seconds, using the last sample as the hint.
        let last = raw.last ?? 0
        let seconds = last > 0 && last < floor(duration * 1000 / 2)
        timeline = seconds ? raw : raw.map { $0 / 1000 }
    }

    // VideoProgressScrubbingPolicy keeps each tile proportional and the playhead centered.
    struct Tile: Identifiable {
        let id: Int
        let frame: Frame
        let left, width: Double
    }
    var sampleStep: Double {
        var step = duration / Double(images.count * columns * rows)
        if timeline.count > 1, let first = timeline.first,let last = timeline.last,last > first {
            step = (last - first) / Double(timeline.count - 1)
        }
        return max(1,min(15,floor(step * 1000) / 1000))
    }
    func dimensions(_ width:Double) -> (width:Double,height:Double) {
        let safe = width.isFinite && width > 0 ? width : 360
        let h:Double = safe >= 900 ? 60 : (safe >= 600 ? 54 : (safe >= 340 ? 46 : 40))
        let aspect = min(1.48,max(1.25,Double(self.width) / Double(height)))
        return (min(90,max(50,floor(h * aspect))),h)
    }
    func tiles(at target:Double,width:Double) -> [Tile] {
        guard width > 0,width <= 8192,width.isFinite,target.isFinite,duration < 1e12 else { return [] }
        let step = sampleStep
        let unit = dimensions(width).width
        let slot = max(0,min(duration,target)) / step
        let radius = width / (2 * unit)
        let lo = max(0,Int(floor(slot - radius - 1)))
        let hi = min(Int(ceil(duration / step)) - 1,Int(ceil(slot + radius + 1)))
        guard hi >= lo else { return [] }
        var result = [Tile]()
        for i in lo...hi {
            let a = Double(i) * step
            let b = min(duration,a + step)
            let size = unit * max(0.05,min(1,(b - a) / step))
            let left = width / 2 + (Double(i) - slot) * unit
            guard left + size > 0,left < width,let frame = frame(at:(a+b)/2) else { continue }
            result.append(Tile(id:i,frame:frame,left:left,width:size))
        }
        return result
    }

    func frame(at time: Double) -> Frame? {
        guard time.isFinite else { return nil }
        let perImage = columns * rows
        let last = images.count * perImage - 1
        var index: Int
        if timeline.isEmpty {
            index = Int((min(1, max(0, time / duration)) * Double(last)).rounded())
        } else {
            var lo = 0, hi = timeline.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if timeline[mid] <= time { lo = mid + 1 } else { hi = mid }
            }
            index = min(last, max(0, lo - 1))
        }
        guard let url = images[index / perImage].secureURL, let host = url.host?.lowercased(),
              ["hdslb.com","biliimg.com","bilivideo.com","bilibili.com"].contains(where:{
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        let offset = index % perImage
        return Frame(url:url, x:(offset % columns) * width, y:(offset / columns) * height,
                     width:width, height:height, columns:columns, rows:rows)
    }
}

enum PlayerSurfacePolicy {
    // Native full-screen tools and the lock shield have different defaults,
    // but must both respect the timeout selected in the player settings.
    static func controlDelay(_ selection:Int,defaultSeconds:Int) -> Int? {
        guard selection != -1 else { return nil }
        return [8,15,30].contains(selection) ? selection : defaultSeconds
    }
    static func hideDelay(_ selection: Int, playing: Bool, accessible: Bool, active: Bool) -> Int? {
        guard active, playing, !accessible else { return nil }
        return controlDelay(selection,defaultSeconds:4)
    }
    enum Rule: Int, CaseIterable {
        case off, paused, always
        var title: String { ["关闭","仅暂停时","始终允许"][rawValue] }
    }
    static let modes: [(Rule,Rule)] = [(.off,.off),(.always,.off),(.off,.always),(.always,.always),
        (.paused,.paused),(.paused,.off),(.off,.paused),(.always,.paused),(.paused,.always)]
    static func rule(_ code: Int, tall: Bool) -> Rule {
        let pair = modes[modes.indices.contains(code) ? code : 0]
        return tall ? pair.0 : pair.1
    }
    static func changing(_ code:Int, tall: Bool, to rule: Rule) -> Int {
        let other = self.rule(code,tall:!tall)
        return modes.firstIndex { tall ? $0.0 == rule && $0.1 == other : $0.1 == rule && $0.0 == other } ?? 0
    }
    static func allowCollapse(_ code:Int, tall:Bool, paused:Bool) -> Bool {
        switch rule(code,tall:tall) {
        case .off: return false
        case .paused: return paused
        case .always: return true
        }
    }
    static func position(x:Double, width:Double, duration:Double) -> Double? {
        guard x.isFinite, width.isFinite, width > 0, duration.isFinite, duration > 0 else { return nil }
        return min(1,max(0,x / width)) * duration
    }
}

// VideoDetailPlatformPolicy.resolvePhoneFullscreenEnterOrientation and SettingsModels.
// The regular expand button requests landscape in AUTO, including on portrait clips.
// The distinct portrait action remains available. iPad windows keep their geometry.
enum PhoneExpansion: Int, CaseIterable {
    case automatic, unchanged, vertical, horizontal
    var label:String { ["自动","不改方向","竖屏","横屏"][rawValue] }
    static func request(_ raw:Int,phone:Bool,portraitAction:Bool) -> PhoneExpansion? {
        guard phone else { return nil }
        if portraitAction { return .vertical }
        switch PhoneExpansion(rawValue:raw) ?? .automatic {
        case .unchanged: return nil
        case .vertical: return .vertical
        case .automatic,.horizontal: return .horizontal
        }
    }
}

// VideoProgressScrubbingPolicy.ProgressScrubSession (675). Times in seconds, coordinates in points.
// FineScrubbingGuide shares one first-guide claim per process; the preference is never written here.
enum FineScrubGuide {
    static let duration: TimeInterval = 1.5
    private static let lock = NSLock()
    private static var shown = false
    static func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if shown { return false }
        shown = true
        return true
    }
    static func markShown() {
        lock.lock()
        shown = true
        lock.unlock()
    }
    static func resetForTesting() {
        lock.lock()
        shown = false
        lock.unlock()
    }
}

struct TimelineDrag {
    let origin:Double
    private(set) var time:Double
    private(set) var fine = false
    private(set) var cancelled = false
    private(set) var chapter:String?
    private var departed:Bool
    private var anchor,anchorX,lastTouchX:Double
    private var reanchoredAfterFineExit = false
    private var disabledFineAttempt = false
    private let relative:Bool
    private let duration:Double
    private let width:Double

    init?(origin:Double,x:Double,width:Double,duration:Double,relative:Bool) {
        guard origin.isFinite,
              let absolute = PlayerSurfacePolicy.position(x:x,width:width,duration:duration) else { return nil }
        let initial = min(duration,max(0,origin))
        self.origin = initial
        self.relative = relative
        self.duration = duration
        self.width = width
        time = relative ? initial : absolute
        anchor = time
        anchorX = x
        lastTouchX = x
        departed = abs(time - initial) >= Self.threshold(duration,0.03,2.5,8)
    }
    private static func threshold(_ d:Double,_ ratio:Double,_ low:Double,_ high:Double) -> Double {
        min(high,max(low,(d*ratio*1000).rounded()/1000))
    }
    private static func resolveFine(currentlyActive:Bool,enabled:Bool,up:Double) -> Bool {
        guard enabled else { return false }
        return currentlyActive ? up > 12 : up >= 36
    }
    var shouldOfferFineScrubbingOnRelease:Bool { disabledFineAttempt && !cancelled }
    var commit:Double? { cancelled ? nil : time }
    func hint(allowFine:Bool,showGuide:Bool = true) -> String? {
        if cancelled { return "松手取消跳转" }
        if let chapter { return "吸附 · " + chapter }
        if fine { return "精准时间轴" }
        if relative {
            if allowFine { return showGuide ? "相对拖动 · 上滑精准" : nil }
            return "相对位移拖动"
        }
        return allowFine && showGuide ? "上滑进入精准时间轴" : nil
    }
    mutating func update(x:Double,up:Double,allowFine:Bool,snap:Bool,chapters:[Chapter],peaks:[Double] = []) {
        guard x.isFinite,up.isFinite else { return }
        defer { lastTouchX = x }
        // 关闭时只观察上滑意图，不改变精度或拖动锚点；下滑退回后不再询问。
        disabledFineAttempt = Self.resolveFine(currentlyActive:disabledFineAttempt,enabled:!allowFine,up:up)
        let next = allowFine && Self.resolveFine(currentlyActive:fine,enabled:true,up:up)
        if next != fine {
            if next {
                fine = true
                anchor = time
                anchorX = lastTouchX
            } else {
                // 退出精准时间轴后，本手势内以退出前的触点为锚点继续相对滑动，避免跳到绝对 X。
                fine = false
                reanchoredAfterFineExit = true
                anchor = time
                anchorX = lastTouchX
            }
        }
        let span = fine ? max(duration*0.25,min(duration,60)) : duration
        let displacement = (((x-anchorX)/width)*span*1000).rounded()/1000
        let raw = fine || relative || reanchoredAfterFineExit ? anchor + displacement : (x/width)*duration
        time = min(duration,max(0,raw))
        if !fine && (relative || reanchoredAfterFineExit) && (raw <= 0 || raw >= duration) {
            anchor = time
            anchorX = x
        }
        let delta = abs(time-origin)
        departed = departed || delta >= Self.threshold(duration,0.03,2.5,8)
        cancelled = snap && departed && delta <= Self.threshold(duration,0.018,1.5,5)
        chapter = nil
        if cancelled { time = origin; return }
        guard snap,!fine else { return }
        let target = time
        let points = chapters.filter { $0.start > 0 && $0.start < duration }
        let tolerance = Self.threshold(duration,0.012,1,4)
        let nearest = points.min(by:{ abs($0.start-target) < abs($1.start-target) })
        if let peak = peaks.min(by:{ abs($0-target) < abs($1-target) }),
           abs(peak-target) <= tolerance,abs(peak-target) < (nearest.map { abs($0.start-target) } ?? .infinity) {
            time = peak
            chapter = "高能时刻"
        } else if let nearest,abs(nearest.start-target) <= tolerance {
            time = nearest.start
            chapter = nearest.text.isEmpty ? "章节" : nearest.text
        }
    }
}
