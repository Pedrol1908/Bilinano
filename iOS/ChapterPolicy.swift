// GPL-3.0 · ViewPointSegmentBarPolicy, TwoFingerSpeedGesturePolicy
import Foundation

struct Chapter: Identifiable, Equatable {
    let start, end, seek:Double
    let text, image:String
    var id:Double { start }
    func fraction(_ at:Double) -> Double {
        guard end > start,at.isFinite else { return 0 }
        return max(0,min(1,(at-start)/(end-start)))
    }
    static func normalized(_ points:[Wire], duration:Double) -> [Self] {
        guard duration.isFinite,duration > 0 else { return [] }
        var chapters = [Self]()
        for row in points.sorted(by:{ $0["from"].real < $1["from"].real }) {
            let raw = row["from"].real, text = row["content"].text.trimmed
            let seek = max(0,min(duration,raw))
            let start = max(seek,chapters.last?.end ?? 0)
            let end = min(duration,row["to"].real)
            if !text.isEmpty, end > start {
                chapters.append(Self(start:start,end:end,seek:seek,text:text,image:row.first("imgUrl","img_url")))
            }
        }
        return chapters
    }
    static func at(_ position:Double, in list:[Self]) -> Self? {
        guard let last = list.last else { return nil }
        if position >= last.end { return last }
        return list.last { position >= $0.start && position < $0.end }
    }
}

enum TwoFingerRate {
    static func target(_ original:Float, axis:Int, x:Double, y:Double, width:Double, height:Double,
                       locked:Bool = false, rates:[Float] = Pai.speeds) -> Float? {
        guard axis == 1 || axis == 2,x.isFinite,y.isFinite,width > 0,height > 0,
              let nearest = rates.indices.min(by:{ abs(rates[$0]-original) < abs(rates[$1]-original) }) else { return nil }
        let displacement = axis == 1 ? -y : x
        if !locked && (abs(displacement) < 8 || abs(displacement) <= abs(axis == 1 ? x : y)) { return nil }
        let step = max(72,0.12 * (axis == 1 ? height : width))
        let amount = Int(min(Double(rates.count),max(-Double(rates.count),displacement/step)))
        return rates[min(rates.count-1,max(0,nearest+amount))]
    }
}

// BangumiEpisodeSkipPolicy uses half-open millisecond ranges, once per episode.
struct EpisodeCut:Hashable,Codable,Sendable {
    enum Kind:String,Codable,Sendable { case opening = "op", ending = "ed" }
    let kind:Kind
    let start,end:Double

    static func read(_ skip:Wire) -> [Self]? {
        var results = [Self]()
        for kind in [Kind.opening,.ending] {
            let row = skip[kind.rawValue]
            let first = max(0,row["start"].int)
            let last = row["end"].int
            guard last > first else { continue }
            results.append(Self(kind:kind,start:Double(first)/1000,end:Double(last)/1000))
        }
        return results.isEmpty ? nil : results
    }
    func destination(at time:Double,duration:Double,consumed:Set<Kind>) -> Double? {
        let until = duration > 0 ? min(end,duration) : end
        guard !consumed.contains(kind),time.isFinite,time >= start,time < until else { return nil }
        return until
    }
}
