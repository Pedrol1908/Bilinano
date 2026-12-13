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

// PlaybackCompletionPolicy and FullscreenDoubleTapPolicy, with independent playlist and multipart preferences.
enum CompletionChoice:Int,CaseIterable {
    case automatic, stop, ordered, repeatOne, loop
    var title:String {
        switch self {
        case .automatic: return "跟随续播设置"
        case .stop: return "播完暂停"
        case .ordered: return "顺序播放"
        case .repeatOne: return "单集循环"
        case .loop: return "列表循环"
        }
    }
    enum Action:Equatable { case stop, repeatCurrent, part(Int), entry(Int) }
    func next(current:Int,parts:[Int],index:Int?,count:Int,autoParts:Bool,autoList:Bool,
              interacting:Bool = false) -> Action {
        guard !interacting,self != .stop else { return .stop }
        if self == .repeatOne { return .repeatCurrent }
        if let i = parts.firstIndex(of:current),i+1 < parts.count {
            return self != .automatic || autoParts ? .part(parts[i+1]) : .stop
        }
        if let index,index >= 0,index < count, index+1 < count {
            return self != .automatic || autoList ? .entry(index+1) : .stop
        }
        guard self == .loop else { return .stop }
        if count > 1,index != nil { return .entry(0) }
        if parts.count > 1,let first = parts.first { return .part(first) }
        return .repeatCurrent
    }
}

enum PlayerTap:Equatable {
    case seek(Int), toggle
    static func action(x:Double,isPlaying:Bool,step:Int) -> Self {
        guard isPlaying,x.isFinite else { return .toggle }
        let seconds = min(60,max(5,step))
        if x < 0.3 { return .seek(-seconds) }
        if x > 0.7 { return .seek(seconds) }
        return .toggle
    }
}

// VideoPlayerSectionPolicy.kt and FullscreenPlayerOverlay.kt
enum ScreenDrag:Equatable {
    case seek, volume, shade
    static func accepts(x:Double,y:Double,width:Double,height:Double) -> Bool {
        guard width.isFinite,height.isFinite,width > 0,height > 0 else { return false }
        let edge = min(width / 2,48)
        let scale = min(1,height * 0.5 / 104)
        return x >= edge && x < width-edge && y >= 48*scale && y <= height-56*scale
    }
    static func mode(x:Double,width:Double,dx:Double,dy:Double) -> Self? {
        guard width > 0,width.isFinite,x.isFinite,dx.isFinite,dy.isFinite else { return nil }
        if x < width * 0.3 { return abs(dy) > abs(dx) ? .shade : nil }
        if x > width * 0.7 { return abs(dy) > abs(dx) ? .volume : nil }
        return abs(dx) >= 1 && abs(dx) >= abs(dy)*1.2 ? .seek : nil
    }
    static func span(_ duration:Double) -> Double {
        guard duration > 0,duration.isFinite else { return 0 }
        if duration < 60 { return duration }
        if duration < 1380 { let k = (duration-1380)/209; return 100-k*k }
        if duration < 2700 { let k = (duration-1380)/295; return 100+k*k }
        return 177 * atan((duration-2700)/1000) + 120
    }
    static func target(start:Double,duration:Double,dx:Double,width:Double,fixed:Int) -> Double? {
        guard duration > 0,width > 0,[start,duration,dx,width].allSatisfy(\.isFinite) else { return nil }
        let seconds = fixed > 0 ? Double(min(fixed,600)) : span(duration)
        let delta = (dx / width * seconds * 1000).rounded(.towardZero)/1000
        return min(duration,max(0,start + delta))
    }
    static func cancel(x:Double,y:Double,width:Double,height:Double) -> Bool {
        width > 0 && height > 0 && y <= height/8 && (x <= width/8 || x >= width*7/8)
    }
    static func commit(start:Double,target:Double) -> Bool {
        start.isFinite && target.isFinite && (abs(target-start) * 1000).rounded() >= 800
    }
    static func temporaryRate(_ dx:Double) -> Float {
        let values:[Float] = [0.5,0.75,1,1.25,1.5,2,2.5,3,4,5]
        guard dx.isFinite else { return 2 }
        let offset = Int(max(-5,min(4,dx/44)))
        return values[5+offset]
    }
}
