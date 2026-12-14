// GPL-3.0 · ViewPointSegmentBarPolicy, TwoFingerSpeedGesturePolicy
import Foundation

struct Chapter: Identifiable, Equatable, Codable, Sendable {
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
        for row in points.filter({ $0["from"].real.isFinite && $0["to"].real.isFinite }).sorted(by:{ $0["from"].real < $1["from"].real }) {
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
    // VideoPlayerSectionPolicy uses the original start, including overlaps.
    static func adjacent(_ position:Double, in list:[Self], forward:Bool) -> Self? {
        guard position.isFinite,position >= 0 else { return nil }
        if forward { return list.first { $0.seek > position + 1.5 } }
        guard let i = list.lastIndex(where:{ $0.seek <= position }) else { return nil }
        return list[i == 0 || position - list[i].seek > 3 ? i : i-1]
    }
    static func tapSide(_ fraction:Double) -> Bool? {
        guard (0...1).contains(fraction) else { return nil }
        return fraction > 0.55 ? true : (fraction < 0.45 ? false : nil)
    }
    // Offline playback must not fetch chapter stills or persist signed picture URLs.
    var offline:Self {
        Self(start:start,end:end,seek:seek,text:text,image:"")
    }
    static func at(_ position:Double, in list:[Self]) -> Self? {
        guard let last = list.last else { return nil }
        if position >= last.end { return last }
        return list.last { position >= $0.start && position < $0.end }
    }
}

// Two short, same-side two-finger taps on a single part, with a centre dead zone.
struct ChapterTap {
    private var last:(key:String,forward:Bool,time:Double)?
    mutating func take(key:String,x:Double,at now:Double) -> Bool? {
        guard !key.isEmpty,now.isFinite,let forward = Chapter.tapSide(x) else { last = nil; return nil }
        if let last,last.key == key,last.forward == forward,now >= last.time,now-last.time <= 0.420 {
            self.last = nil
            return forward
        }
        last = (key,forward,now)
        return nil
    }
}

// Full-screen choices with an exact native AVLayerVideoGravity equivalent.
enum FrameMode:Int,CaseIterable,Sendable {
    case fit, fill, stretch, width, height
    var title:String { ["自动","裁剪","拉伸","等宽","等高"][rawValue] }
    enum Gravity { case fit, fill, stretch }
    func gravity(full:Bool,pip:Bool,width:Double,height:Double,videoWidth:Double,videoHeight:Double) -> Gravity {
        guard full,!pip else { return .fit }
        switch self {
        case .fit: return .fit
        case .fill: return .fill
        case .stretch: return .stretch
        case .width,.height:
            guard [width,height,videoWidth,videoHeight].allSatisfy({ $0.isFinite && $0 > 0 }) else { return .fit }
            let screen = width/height
            let content = videoWidth/videoHeight
            guard screen.isFinite,content.isFinite else { return .fit }
            return (self == .width ? screen > content : screen < content) ? .fill : .fit
        }
    }
}

struct FrameSession {
    private var items:[String:FrameMode] = [:]
    private var order = [String]()
    func mode(for content:String,default fallback:Int) -> FrameMode {
        items[content] ?? FrameMode(rawValue:fallback) ?? .fit
    }
    mutating func set(_ mode:FrameMode,for content:String) {
        guard !content.isEmpty else { return }
        order.removeAll { $0 == content }
        order.append(content)
        items[content] = mode
        if order.count > 16 { items[order.removeFirst()] = nil }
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
    static func temporaryRate(_ dx:Double,base:Float = 2,mode:Int = 1) -> Float {
        let start = RateChoices.hold(base)
        guard dx.isFinite,mode != 0 else { return start }
        if mode == 2 {
            let tenths = (Double(min(start,5))*10).rounded(.toNearestOrEven)
            let change = (max(0,abs(dx)-18)/14).rounded(.towardZero)
            return Float(max(5,min(50,tenths + (dx < 0 ? -change : change)))) / 10
        }
        let values:[Float] = [0.5,0.75,1,1.25,1.5,2,2.5,3,4,5]
        let index = values.indices.min(by:{ abs(values[$0]-start) < abs(values[$1]-start) }) ?? 5
        return values[max(0,min(values.count-1,index + Int(max(-10,min(10,dx/44)))))]
    }
    static func lock(startY:Double,y:Double,height:Double) -> Bool {
        guard height.isFinite,height > 0,startY.isFinite,y.isFinite,abs(y-startY) >= 24 else { return false }
        let zone = min(96,height/4)
        return y <= zone || y >= height-zone
    }
    static func unlock(startX:Double,width:Double,dy:Double,elapsed:Double) -> Bool {
        width > 0 && startX >= width/2 && dy >= 24 && elapsed >= 1
    }
}

// PlaybackSpeedPolicy.kt. Persist a normalized list and always keep 1× available.
enum RateChoices {
    static func parse(_ input:String) -> Float? {
        var raw = input.trimmed
        if raw.hasSuffix("x") { raw.removeLast() }
        guard !raw.isEmpty,raw.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) else { return nil }
        let pieces = raw.split(separator:".",omittingEmptySubsequences:false)
        guard pieces.count <= 2,pieces.count == 1 || (1...2).contains(pieces[1].count),
              let value = Float(raw),value.isFinite,(0.1...8).contains(value) else { return nil }
        return (value*100).rounded()/100
    }
    static func list(_ saved:String) -> [Float] {
        guard !saved.isEmpty else { return Pai.speeds }
        let parsed = saved.split(separator:",").compactMap { parse(String($0)) }
        return Set(parsed + [1]).sorted()
    }
    static func encode(_ values:[Float]) -> String {
        values.map { String(format:"%g",$0) }.joined(separator:",")
    }
    static func menu(_ defaults:UserDefaults = .standard) -> [Float] {
        list(defaults.string(forKey:"rateOptions") ?? "")
    }
    static func hold(_ value:Float) -> Float {
        guard value.isFinite else { return 2 }
        return (min(8,max(1,value))*100).rounded()/100
    }
    static func preferred(_ defaults:UserDefaults = .standard) -> Float {
        let key = defaults.bool(forKey:"rememberRate") && defaults.object(forKey:"recentRate") != nil ? "recentRate" : "initialRate"
        let speed = defaults.float(forKey:key)
        return menu(defaults).contains(speed) ? speed : 1
    }
}

struct HeldRate {
    private(set) var previous:Float?
    private(set) var locked = false
    mutating func begin(_ rate:Float) {
        if previous == nil { previous = rate }
    }
    mutating func lock() { locked = previous != nil }
    mutating func release(force:Bool = false) -> Float? {
        guard !locked || force else { return nil }
        let saved = previous
        self = HeldRate()
        return saved
    }
}
