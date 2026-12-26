// GPL-3.0 · VideoFrameAnnotationPolicy.kt and VideoPostcardModels.kt.
import Foundation

enum FrameAnnotationPolicy {
    enum Ink:Int,CaseIterable,Sendable {
        case red = 0xFF3B30, yellow = 0xFFCC00, blue = 0x0A84FF, white = 0xFFFFFF
        var name:String {
            switch self {
            case .red:return "红色"
            case .yellow:return "黄色"
            case .blue:return "蓝色"
            case .white:return "白色"
            }
        }
    }
    enum Tip:Double,CaseIterable,Sendable {
        case fine = 0.007, medium = 0.011, heavy = 0.018
        var name:String {
            switch self {
            case .fine:return "细"
            case .medium:return "中"
            case .heavy:return "粗"
            }
        }
    }
    struct Sample:Equatable,Sendable {
        let x,y:Double
        let pressure:Double?
        init?(x:Double,y:Double,width:Double,height:Double,pressure:Double?) {
            guard x.isFinite,y.isFinite,width.isFinite,height.isFinite,width > 0,height > 0 else { return nil }
            self.x = max(0,min(1,x/width))
            self.y = max(0,min(1,y/height))
            self.pressure = pressure.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
    }
    struct Stroke:Sendable {
        let ink:Ink
        let tip:Tip
        var points:[Sample]
        func width(shortSide:Double) -> Double {
            guard shortSide.isFinite,shortSide > 0 else { return 0 }
            var sum = 0.0
            var count = 0
            for sample in points {
                if let pressure = sample.pressure { sum += pressure; count += 1 }
            }
            let scale = FrameAnnotationPolicy.pressureScale(count > 0 ? sum/Double(count) : nil)
            return min(max(2,shortSide * 0.06),max(2,tip.rawValue * shortSide * scale))
        }
    }
    static func pressureScale(_ value:Double?) -> Double {
        guard let value,value.isFinite,value > 0 else { return 1 }
        return min(1.55,0.65 + min(value,1.2) * 0.75)
    }
    static func hover(pointer:Bool,scrubbing:Bool,x:Double,width:Double,duration:Double) -> Double? {
        guard pointer,!scrubbing,x.isFinite,width.isFinite,width > 0,duration.isFinite,duration > 0 else { return nil }
        return min(1,max(0,x/width)) * duration
    }
    static func line(_ raw:String,limit:Int) -> String {
        guard limit > 0 else { return "" }
        let normalized = raw.replacingOccurrences(of:"\r",with:" ").split(separator:"\n")
            .map { $0.split(whereSeparator:{ $0 == " " || $0 == "\t" }).joined(separator:" ") }
            .filter { !$0.isEmpty }.joined(separator:"\n")
        guard normalized.count > limit else { return normalized }
        return String(normalized.prefix(limit - 1)).trimmingCharacters(in:.whitespacesAndNewlines) + "…"
    }
    static func quote(primary:String?,secondary:String?,nearby:[String]) -> String {
        let a = line(primary ?? "",limit:72)
        let b = line(secondary ?? "",limit:72)
        if !a.isEmpty,!b.isEmpty,a != b { return line(a + "\n" + b,limit:110) }
        if !a.isEmpty { return a }
        if !b.isEmpty { return b }
        return line(nearby.first ?? "",limit:72)
    }
    static func nearby(_ candidates:[(Double,String)],at second:Double) -> [String] {
        guard second.isFinite,second >= 0 else { return [] }
        var best:[(distance:Double,text:String)] = []
        for (time,raw) in candidates {
            let distance = abs(time-second)
            guard time >= 0,distance <= 5 else { continue }
            let cleaned = line(raw,limit:48).replacingOccurrences(of:"\n",with:" ")
            guard cleaned.count >= 2 else { continue }
            if let index = best.firstIndex(where:{ $0.text == cleaned }) {
                guard distance < best[index].distance else { continue }
                best.remove(at:index)
            }
            let insertion = best.firstIndex(where:{ $0.distance > distance }) ?? best.count
            best.insert((distance,cleaned),at:insertion)
            if best.count > 6 { best.removeLast() }
        }
        return best.map(\.text)
    }
}
