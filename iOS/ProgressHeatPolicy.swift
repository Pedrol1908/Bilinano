// GPL-3.0 · PbpProgressPolicy, VideoProgressScrubbingPolicy and PlayerUpNextAndDrawerOverlays
import Foundation

struct HeatPoint:Equatable,Sendable {
    let position:Double
    let intensity:Double
    var hot:Bool { intensity >= 0.7 }
}

struct ProgressHeat:Sendable {
    let points:[HeatPoint]
    let step:Int
    init?(data:Wire,duration:Double) {
        guard data["code"].int == 0 else { return nil }
        let content = data["events"].exists ? data : data.payload
        let values = content["events"]["default"].list
        guard values.count <= 100_000 else { return nil }
        self.init(step:content["step_sec"].int,values:values.compactMap { Double($0.text) },duration:duration)
    }
    init?(step:Int,values:[Double],duration:Double) {
        guard duration.isFinite,duration > 0,step > 0,!values.isEmpty,values.allSatisfy(\.isFinite),
              let peak = values.max(),peak > 0 else { return nil }
        self.step = step
        points = values.enumerated().map { index, value in
            HeatPoint(position:min(duration,Double(index)*Double(step)),intensity:max(0,min(1,value/peak)))
        }
    }
    // PbpProgressPolicy.buildPbpRidgeSamples maps the original bucket index
    // against the latest player duration. The first duration can be a short
    // metadata hint. Never use its clipped tail as the new sample timeline.
    private func timeline(_ duration:Double) -> [HeatPoint] {
        guard let last = points.last,last.position != min(duration,Double(points.count-1)*Double(step))
        else { return points }
        return points.enumerated().map { index,sample in
            HeatPoint(position:min(duration,Double(index)*Double(step)),intensity:sample.intensity)
        }
    }
    func peaks(duration:Double,chapters:[Chapter]) -> [Double] {
        guard duration.isFinite,duration > 0,points.count > 2 else { return [] }
        let samples = timeline(duration)
        var result = [Double]()
        let starts = chapters.map(\.start).filter { $0 > 0 && $0 < duration }
        let gap = (duration * 15).rounded()/1000
        for i in 1..<(samples.count-1) {
            let sample = samples[i]
            guard sample.intensity >= 0.72,
                  sample.intensity >= samples[i-1].intensity,
                  sample.intensity >= samples[i+1].intensity,
                  sample.position > 0,sample.position < duration else { continue }
            if let last = result.last,sample.position-last < duration * 0.05 { continue }
            guard !starts.contains(where:{ abs(sample.position - $0) < gap }) else { continue }
            result.append(sample.position)
        }
        return result
    }
    // Keep the highest point per horizontal bin for very long content.
    func trace(width:Double,duration:Double) -> [HeatPoint] {
        guard width.isFinite,width > 0,duration.isFinite,duration > 0 else { return [] }
        let columns = max(1,min(4096,width.rounded(.up)))
        let samples = timeline(duration)
        if samples.count <= Int(columns) { return samples }
        var last = -1
        var result = [HeatPoint]()
        for sample in samples {
            let index = Int(min(1,sample.position/duration)*columns)
            if last != index { result.append(sample); last = index }
            else if let prev = result.last,prev.intensity < sample.intensity { result[result.count-1] = sample }
        }
        return result
    }
}

// PortraitPageSupplement remembers the two PBP sources across a short
// round trip. Retain normalized numbers only, never signed URLs, account
// credentials, loaded comments or a reference to the old transport.
struct PortraitHeatMemory:Sendable {
    @MainActor final class Store {
        var curves = PortraitHeatMemory()
    }
    struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let bv:String
        let cid,aid:Int
        init?(scope:HistoryScope,bv:String,cid:Int,aid:Int) {
            guard !bv.trimmed.isEmpty,cid > 0,aid >= 0 else { return nil }
            self.scope = scope
            self.bv = bv
            self.cid = cid
            self.aid = aid
        }
    }
    struct Entry:Sendable {
        let curve:ProgressHeat
        let densityMS:Int?
        var density:Bool { densityMS != nil }
    }
    private var entries:[Key:Entry] = [:]
    private var order:[Key] = []
    static func milliseconds(_ duration:Double) -> Int? {
        guard duration.isFinite,duration > 0,duration <= 86400 else { return nil }
        let ms = Int((duration * 1000).rounded())
        return ms > 0 ? ms : nil
    }
    mutating func lookup(_ key:Key,duration:Double,allowDensity:Bool) -> Entry? {
        guard let ms = Self.milliseconds(duration),let entry = entries[key],
              !entry.density || (allowDensity && entry.densityMS == ms) else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry
    }
    mutating func remember(_ curve:ProgressHeat,key:Key,duration:Double,density:Bool,complete:Bool) {
        guard complete,let ms = Self.milliseconds(duration),curve.points.count > 1,
              curve.points.count <= 100_000 else { return }
        // An official time series can be reprojected to the final duration.
        // Density bins depend on the actual duration used to build them.
        if density,let previous = entries[key],!previous.density { return }
        entries[key] = Entry(curve:curve,densityMS:density ? ms : nil)
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 4 || entries.values.reduce(0,{ $0 + $1.curve.points.count }) > 120_000 {
            entries[order.removeFirst()] = nil
        }
    }
}

struct DanmakuDensity:Sendable {
    let step:Int
    let duration:Double
    private(set) var counts:[Double]
    init?(duration:Double) {
        guard duration.isFinite,duration > 0,duration <= 1_000_000 else { return nil }
        self.duration = duration
        let bucket = max(2,min(10,Int(duration)/240))
        step = bucket
        counts = Array(repeating:0,count:Int(ceil(duration/Double(bucket))))
    }
    mutating func add(_ start:Double) {
        guard start.isFinite,start >= 0,start < duration else { return }
        counts[Int(start)/step] += 1
    }
    var heat:ProgressHeat? { ProgressHeat(step:step,values:counts,duration:duration) }
}

struct NextHighlight:Equatable,Sendable {
    let time:Double
    let label:String
    static func after(_ position:Double,duration:Double,peaks:[Double],chapters:[Chapter]) -> Self? {
        let start = position + 8
        let end = min(position + 120,duration - 2)
        guard duration.isFinite,duration > 15,start < end else { return nil }
        if let time = peaks.first(where:{ start...end ~= $0 }) {
            return Self(time:time,label:"跳到高能处")
        }
        guard let chapter = chapters.first(where:{ start...end ~= $0.start }) else { return nil }
        return Self(time:chapter.start,label:"跳到「" + String(chapter.text.prefix(10)) + "」")
    }
}
