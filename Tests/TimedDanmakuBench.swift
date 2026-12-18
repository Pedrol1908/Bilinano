// GPL-3.0 · Compare the previous Canvas prefix scan and TimedDanmakuWindow.
// Built with -O on the same Mac. Times cover selection only, never rasterization.
import Foundation

@main struct TimedDanmakuBench {
    struct Scene:Sendable,Equatable {
        let id:Int
        let start:Double
        let duration:Int
        func paints(_ time:Double) -> Bool {
            guard let ms = Int(exactly:((time-start)*1000).rounded(.down)) else { return false }
            return ms >= 0 && ms < duration
        }
    }
    @inline(never) static func original(_ rows:[Scene],_ time:Double) -> [Scene] {
        var active:[Scene] = []
        for row in rows {
            if row.start > time { break }
            if row.paints(time) { active.append(row) }
        }
        return active
    }
    @inline(never) static func indexed(_ index:TimedDanmakuWindow<Scene>,_ time:Double) -> [Scene] {
        index.active(at:time).filter { $0.paints(time) }
    }
    static func run(_ count:Int) {
        let rows = (0..<count).map { Scene(id:$0,start:Double($0)/2,duration:1000+($0%7)*500) }
        let now = { DispatchTime.now().uptimeNanoseconds }
        let t0 = now()
        let index = TimedDanmakuWindow(rows) { ($0.start,$0.start+Double($0.duration)/1000+0.1) }
        let setup = now()-t0
        // 30 fps. Start at 0, seek to 80%, rewind to 30%, then jump near the end.
        let duration = Double(count)/2
        var clock:[Double] = []
        for fraction in [0.0,0.80,0.30,0.95] {
            for frame in 0..<300 { clock.append(duration*fraction+Double(frame)/30) }
        }
        for time in clock {
            precondition(original(rows,time) == indexed(index,time),"mode 7 membership changed")
        }
        func measure(_ work:(Double) -> [Scene]) -> (UInt64,Int) {
            let start = now()
            var total = 0
            for time in clock {
                for row in work(time) { total = total &* 31 &+ row.id }
            }
            return (now()-start,total)
        }
        var scans:[UInt64] = [],windows:[UInt64] = []
        for trial in 0..<5 {
            let before = { measure { original(rows,$0) } }
            let after = { measure { indexed(index,$0) } }
            let a:(UInt64,Int), b:(UInt64,Int)
            if trial % 2 == 0 { a = before(); b = after() }
            else { b = after(); a = before() }
            precondition(a.1 == b.1)
            scans.append(a.0)
            windows.append(b.0)
        }
        print("Danmaku benchmark rows \(count) frames \(clock.count) identical true setup_ns \(setup) scan_ns \(scans.sorted()[2]) index_ns \(windows.sorted()[2])")
        print("Danmaku trials ns \(count) scan \(scans) index \(windows)")
    }
    static func main() {
        run(240)
        run(12000)
    }
}
