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

// ChapterListPanel uses the original fromMs for the list, even when the
// normalized progress ribbon clips the start of an overlapping segment.
struct NativeChapterList {
    // The same BV/CID can be opened twice. Bind a list to the playback
    // visit and its output, including offline items with no access log.
    struct Origin:Hashable,Sendable {
        let visit,session,pair,output:UUID
        let page,receiver:UUID?
        let media:String
        let full:Bool
    }
    struct Row:Identifiable,Equatable {
        let id:Int
        let chapter:Chapter
        let from,to:Int
        let limit:Double
        func contains(_ position:Double) -> Bool {
            position >= chapter.seek && position < limit
        }
        func fraction(_ position:Double) -> Double {
            guard position.isFinite,limit > chapter.seek else { return 0 }
            return max(0,min(1,(position-chapter.seek)/(limit-chapter.seek)))
        }
        var range:String { Format.clock(from) + " – " + Format.clock(to) }
    }
    let rows:[Row]
    init(_ chapters:[Chapter],duration:Double) {
        guard duration.isFinite,duration > 0 else { rows = []; return }
        rows = chapters.enumerated().compactMap { offset,value -> Row? in
            let end = min(duration,value.end)
            guard value.seek.isFinite,value.seek >= 0,value.end.isFinite,value.seek < end,
                  let from = Int(exactly:value.seek.rounded(.down)),
                  let to = Int(exactly:end.rounded(.down)) else { return nil }
            return Row(id:offset,chapter:value,from:from,to:to,limit:end)
        }
    }
    func current(_ position:Double) -> Row? {
        guard position.isFinite,position >= 0 else { return nil }
        return rows.last { $0.contains(position) }
    }
    func focus(_ position:Double) -> Int? { current(position)?.id ?? rows.first?.id }
    func adjacent(_ position:Double,forward:Bool) -> Row? {
        guard let target = Chapter.adjacent(position,in:rows.map(\.chapter),forward:forward) else { return nil }
        return rows.first { $0.chapter == target }
    }
    func mayJump(_ row:Row,in available:[Chapter],duration:Double) -> Bool {
        duration.isFinite && row.chapter.seek < duration && rows.contains(row) &&
            available.indices.contains(row.id) && available[row.id] == row.chapter
    }
}

// Two short, same-side two-finger taps on a single part, with a centre dead zone.
enum ChapterBar {
    // ViewPointSegmentBarPolicy, VideoPlayerProgressContent.
    static let persistentKey = "playerChapterPersistent"
    enum Edge:Equatable,Sendable { case top,bottom }
    // OverlayPersistentChapterBar. Measure the active AVKit overlay; the
    // current scene may be a landscape window on a portrait screen.
    struct NativePlacement:Equatable,Sendable {
        let size:CGSize
        let edge:Edge
        let hit:CGRect
        let clearance:CGFloat
        init?(size:CGSize,edge:Edge,top:CGFloat,bottom:CGFloat,left:CGFloat,right:CGFloat) {
            guard size.width.isFinite,size.height.isFinite,size.width > size.height,
                  [top,bottom,left,right].allSatisfy({ $0.isFinite && $0 >= 0 }),
                  size.width-left-right >= 180,size.height-top-bottom >= 100 else { return nil }
            let height:CGFloat = 36
            self.size = size
            self.edge = edge
            hit = CGRect(x:left,y:edge == .top ? top : size.height-bottom-height,
                         width:size.width-left-right,height:height)
            clearance = height + (edge == .top ? top : bottom)
        }
    }
    struct Reservation:Equatable,Sendable {
        let mount:UUID
        let media:String
        let edge:Edge
        let full:Bool
        let height:CGFloat
        var native:NativePlacement? = nil
        func inset(_ side:Edge,key:String?,full:Bool) -> CGFloat {
            guard media == key,self.full == full,edge == side,height.isFinite else { return 0 }
            return max(0,height)
        }
        func nativeHit(_ point:CGPoint,key:String?,size:CGSize) -> Bool {
            guard full,let native,native.size == size,native.edge == edge,
                  inset(edge,key:key,full:true) == native.clearance else { return false }
            return native.hit.contains(point)
        }
    }
    struct NativePress:Equatable,Sendable {
        let bar:Reservation
        let windowFrame:CGRect
        let point:CGPoint
        let seek:UInt
        func accepts(_ end:CGPoint,bar current:Reservation?,frame:CGRect,size:CGSize,key:String?,seek:UInt) -> Bool {
            guard current == bar,self.seek == seek,frame == windowFrame,!frame.isEmpty,
                  bar.nativeHit(point,key:key,size:size),bar.nativeHit(end,key:key,size:size) else { return false }
            return abs(end.x-point.x) <= 8 && abs(end.y-point.y) <= 8
        }
    }
    static func persistent(_ preference:Int,enabled:Bool,chapters:Bool,full:Bool,landscape:Bool,
                           controls:Bool,locked:Bool,composing:Bool,occupied:Bool) -> Edge? {
        guard enabled,chapters,!composing,!full || landscape else { return nil }
        switch preference {
        case 2:return controls || occupied ? nil : .top
        case 1:return controls && !locked ? nil : .bottom
        default:return nil
        }
    }
    static func target(x:CGFloat,width:CGFloat,duration:Double,chapters:[Chapter]) -> Chapter? {
        guard width.isFinite,width > 0,x.isFinite,x >= 0,x <= width,duration.isFinite,duration > 0 else { return nil }
        return Chapter.at(Double(x/width)*duration,in:chapters)
    }
    static func buttonWidth(width:CGFloat,choice:Int,hasChapters:Bool,large:Bool) -> CGFloat {
        guard width.isFinite,width >= 232,hasChapters,choice == 1 || choice == 2 else { return 0 }
        return width < 450 || large ? 40 : min(156,width * 0.22)
    }
    static func current(at seconds:Double,chapters:[Chapter]) -> Chapter? {
        guard seconds.isFinite,seconds >= 0,let chapter = Chapter.at(seconds,in:chapters),
              seconds < chapter.end else { return nil }
        return chapter
    }
}

// The seek filmstrip and the main timeline have different coordinate spaces.
// Clip only the span. An off-screen endpoint must not turn into a false tick.
struct LoopTrack:Equatable,Sendable {
    var a:Double?
    var b:Double?
    var span:ClosedRange<Double>?
    init(_ loop:AbLoop,duration:Double,window:ClosedRange<Double>? = nil) {
        guard loop.hasAnyPoint,duration.isFinite,duration > 0,
              let ms = Int(exactly:(duration * 1000).rounded()),ms > 0 else { return }
        let range = window ?? 0...duration
        let length = range.upperBound - range.lowerBound
        guard length.isFinite,length > 0 else { return }
        let marks = AbLoopPolicy.progress(loop,durationMs:ms)
        func position(_ value:Double) -> Double { (value * duration - range.lowerBound) / length }
        let start = marks.start.map(position),end = marks.end.map(position)
        if let start,(0...1).contains(start) { a = start }
        if let end,(0...1).contains(end) { b = end }
        if let start,let end,max(start,0) < min(end,1) { span = max(start,0)...min(end,1) }
    }
    static func filmstrip(_ loop:AbLoop,duration:Double,target:Double,step:Double,unit:Double,width:Double) -> Self {
        guard target.isFinite,step.isFinite,unit.isFinite,width.isFinite,step > 0,unit > 0,width > 0 else {
            return Self(AbLoop(),duration:0)
        }
        let delta = width / (2 * unit) * step
        let centre = min(duration,max(0,target))
        guard centre.isFinite,delta.isFinite,delta > 0 else { return Self(AbLoop(),duration:0) }
        return Self(loop,duration:duration,window:(centre-delta)...(centre+delta))
    }
    static func voice(_ loop:AbLoop) -> String {
        loop.hasAnyPoint ? "，AB 循环，" + AbLoopPolicy.summary(loop) : ""
    }
}

struct ChapterTap {
    struct Timeline:Hashable {
        let output:UUID
        let seek,scrub:UInt
    }
    private var last:(key:String,forward:Bool,time:Double,timeline:Timeline?)?
    mutating func take(key:String,x:Double,at now:Double,timeline:Timeline? = nil) -> Bool? {
        guard !key.isEmpty,now.isFinite,let forward = Chapter.tapSide(x) else { last = nil; return nil }
        if let last,last.key == key,last.timeline == timeline,last.forward == forward,
           now >= last.time,now-last.time <= 0.420 {
            self.last = nil
            return forward
        }
        last = (key,forward,now,timeline)
        return nil
    }
}

// Full-screen choices with an exact native AVLayerVideoGravity equivalent.
// VideoPlayerSection and VideoSettingsPanel. Mirror the video, not the
// controls, text, captions or pointer coordinates.
struct VideoFlip:Equatable,Sendable {
    var horizontal = false
    var vertical = false
    var enabled:Bool { horizontal || vertical }
    var x:CGFloat { horizontal ? -1 : 1 }
    var y:CGFloat { vertical ? -1 : 1 }
    static func available(custom:Bool,ordinary:Bool,remote:Bool,picture:Bool,quality:Int) -> Bool {
        custom && ordinary && !remote && !picture && ![125,126,129].contains(quality)
    }
    func sample(_ source:CGRect) -> CGRect {
        CGRect(x:horizontal ? 1-source.maxX : source.minX,y:vertical ? 1-source.maxY : source.minY,
               width:source.width,height:source.height)
    }
}

enum FrameMode:Int,CaseIterable,Sendable {
    // Raw values 0–4 keep every stored `fullFrame` preference stable.
    case fit, fill, stretch, width, height, ratio16x9, ratio4x3, original, scaleDown
    var title:String {
        switch self {
        case .fit: return "自动"
        case .fill: return "裁剪"
        case .stretch: return "拉伸"
        case .width: return "等宽"
        case .height: return "等高"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .original: return "原始"
        case .scaleDown: return "限制"
        }
    }
    // AspectRatioMenu order, not raw-value order.
    static let menu:[FrameMode] = [.stretch,.fit,.fill,.width,.height,.original,.scaleDown,.ratio4x3,.ratio16x9]
    // Fixed frames letterbox the outer viewport and fit the source inside it.
    var target:Double? {
        if self == .ratio16x9 { return 16.0/9 }
        if self == .ratio4x3 { return 4.0/3 }
        return nil
    }
    // Only these three own the whole container.
    var fills:Bool { self == .fit || self == .fill || self == .stretch }
    enum Gravity { case fit, fill, stretch }
    func gravity(full:Bool,pip:Bool,width:Double,height:Double,videoWidth:Double,videoHeight:Double) -> Gravity {
        guard full,!pip else { return .fit }
        switch self {
        case .fit,.ratio16x9,.ratio4x3,.original,.scaleDown: return .fit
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
    // VideoAspectRatio.resolveVideoViewportLayout. Source-axis and native-size
    // modes need an explicit, centred viewport; fixed frames letterbox the container.
    func viewport(width:Double,height:Double,videoWidth:Double,videoHeight:Double) -> (width:Double,height:Double) {
        let w = max(1,width), h = max(1,height)
        if videoWidth > 0,videoHeight > 0 {
            let source = videoWidth/videoHeight
            switch self {
            case .width: return (w,Self.atLeastOne(w/source))
            case .height: return (Self.atLeastOne(h*source),h)
            case .original: return (videoWidth,videoHeight)
            case .scaleDown:
                let scale = min(1,w/videoWidth,h/videoHeight)
                return (Self.atLeastOne(videoWidth*scale),Self.atLeastOne(videoHeight*scale))
            default: break
            }
        }
        guard let target = target,target.isFinite,target > 0 else { return (w,h) }
        let container = w/h
        return container > target ? (min(w,Self.atLeastOne(h*target)),h) : (w,min(h,Self.atLeastOne(w/target)))
    }
    // Native-size and limit modes render smaller than the container. AVKit owns its
    // own layout, so the surface is scaled uniformly instead of being resized.
    func viewportScale(full:Bool,pip:Bool,width:Double,height:Double,videoWidth:Double,videoHeight:Double) -> Double {
        guard full,!pip,(self == .original || self == .scaleDown) else { return 1 }
        guard width > 0,height > 0,videoWidth > 0,videoHeight > 0 else { return 1 }
        let container = width/height, source = videoWidth/videoHeight
        let fittedWidth = container > source ? height*source : width
        let fittedHeight = container > source ? height : width/source
        guard fittedWidth > 0,fittedHeight > 0 else { return 1 }
        let box = viewport(width:width,height:height,videoWidth:videoWidth,videoHeight:videoHeight)
        let scale = min(box.width/fittedWidth,box.height/fittedHeight)
        return scale.isFinite && scale > 0 ? scale : 1
    }
    private static func atLeastOne(_ value:Double) -> Double {
        guard value.isFinite else { return 1 }
        return max(1,value.rounded())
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

// VideoPlayerZoomGestureModifier.kt, resolvePortraitZoomedPan and the pinch release
// policy in VideoPlayerSectionPolicy.kt.
enum PlayerZoom {
    static let minimum:Double = 0.86
    static let maximum:Double = 5.35
    static let ceiling:Double = 5
    static let resistance:Double = 0.35
    struct Release:Equatable {
        let scale:Double
        let resetPan:Bool
        let snappedToFill:Bool
    }
    static func zoomed(_ scale:Double) -> Bool { scale > 1.01 }
    // Rubber band only outside 1×–5×; inside that range the raw factor wins.
    static func rubberBand(current:Double,factor:Double) -> Double {
        guard current.isFinite,factor.isFinite,factor > 0 else { return 1 }
        let raw = current*factor
        if raw < 1 {
            let damped = current < 1 ? current + (raw-current)*resistance : 1 - (1-raw)*resistance
            return min(1,max(minimum,damped))
        }
        if raw > ceiling {
            let damped = current > ceiling ? current + (raw-current)*resistance : ceiling + (raw-ceiling)*resistance
            return min(maximum,max(ceiling,damped))
        }
        return raw
    }
    // Container-to-source mismatch a fill gesture would have to cover.
    static func fillScale(width:Double,height:Double,videoWidth:Double,videoHeight:Double) -> Double {
        guard width > 0,height > 0,videoWidth > 0,videoHeight > 0 else { return 1 }
        let screen = width/height, content = videoWidth/videoHeight
        let ratio = max(screen/content,content/screen)
        return ratio > 1.04 && ratio.isFinite ? min(ratio,3) : 1
    }
    static func release(scale:Double,fill:Double,snap:Bool) -> Release {
        let clamped = min(ceiling,max(1,scale.isFinite ? scale : 1))
        guard snap else { return Release(scale:clamped,resetPan:clamped <= 1.01,snappedToFill:false) }
        if clamped < 1.06 { return Release(scale:1,resetPan:true,snappedToFill:false) }
        if fill > 1.05,abs(clamped-fill) <= 0.14 {
            return Release(scale:fill,resetPan:true,snappedToFill:true)
        }
        return Release(scale:clamped,resetPan:false,snappedToFill:false)
    }
    // resolvePortraitZoomedPan: keep the scaled frame covering the viewport.
    static func pan(x:Double,y:Double,dx:Double,dy:Double,scale:Double,width:Double,height:Double) -> (x:Double,y:Double) {
        guard scale > 1,width > 0,height > 0,[x,y,dx,dy,scale].allSatisfy(\.isFinite) else { return (0,0) }
        let limitX = max(0,(width*scale-width)/2), limitY = max(0,(height*scale-height)/2)
        return (min(limitX,max(-limitX,x+dx)),min(limitY,max(-limitY,y+dy)))
    }
    // resolvePlayerPinchPan: zoom around the previous centroid, then clamp.
    static func pinch(x:Double,y:Double,centroid:(Double,Double)?,dx:Double,dy:Double,
                      old:Double,new:Double,width:Double,height:Double) -> (x:Double,y:Double) {
        guard width > 0,height > 0,old > 0,new > 0,[x,y,dx,dy,old,new].allSatisfy(\.isFinite) else { return (0,0) }
        var anchorX = 0.0, anchorY = 0.0
        if let centroid {
            anchorX = (centroid.0 - width/2 - x) * (1 - new/old)
            anchorY = (centroid.1 - height/2 - y) * (1 - new/old)
        }
        return pan(x:x,y:y,dx:dx+anchorX,dy:dy+anchorY,scale:new,width:width,height:height)
    }
}

// VideoPlayerZoomGestureModifier and PlayerZoomGestureUiRegressionTest.
// Work in the unscaled viewport. One pair owns the stream until both fingers lift.
struct ViewportGesture {
    struct Sample:Equatable {
        let x,y,radius:Double
        init?(_ ax:Double,_ ay:Double,_ bx:Double,_ by:Double) {
            x = ax/2 + bx/2
            y = ay/2 + by/2
            radius = hypot(ax-bx,ay-by)/2
            guard x.isFinite,y.isFinite,radius.isFinite,radius > 0 else { return nil }
        }
    }
    enum Action:Equatable {
        case waiting
        case transform(anchor:Sample,dx:Double,dy:Double,factor:Double)
        case speed(axis:Int,dx:Double,dy:Double)
    }
    let first:Sample
    private let canZoom:Bool
    private let nativePinch:Bool
    private let startedZoomed:Bool
    private let speedAxis:Int
    private let slop = 8.0
    private var applied:Sample
    private(set) var speedLocked = false
    private var moving = false
    private var maxTravel = 0.0
    private(set) var pinching = false

    static func allowsTransform(full:Bool,verticalVideo:Bool,locked:Bool) -> Bool {
        !locked && (full || verticalVideo)
    }
    init(start:Sample,scale:Double,canZoom:Bool,axis:Int,nativePinch:Bool = false) {
        first = start
        applied = start
        self.canZoom = canZoom
        self.nativePinch = nativePinch
        startedZoomed = PlayerZoom.zoomed(scale)
        speedAxis = !startedZoomed && (axis == 1 || axis == 2) ? axis : 0
    }
    mutating func move(_ sample:Sample) -> Action {
        let dx = sample.x - first.x, dy = sample.y - first.y
        let distance = hypot(dx,dy)
        let radiusChange = abs(sample.radius-first.radius)
        guard distance.isFinite,radiusChange.isFinite else { return .waiting }
        maxTravel = max(maxTravel,distance,radiusChange)
        let wasPinching = pinching
        if (canZoom || nativePinch) && !pinching && !speedLocked {
            pinching = speedAxis == 0 ? radiusChange >= slop :
                radiusChange >= slop*1.25 && radiusChange > distance*0.75
        }
        if speedAxis != 0 && !pinching {
            let primary = abs(speedAxis == 1 ? dy : dx)
            let secondary = abs(speedAxis == 1 ? dx : dy)
            if primary >= slop*1.5 && primary > secondary { speedLocked = true }
            if speedLocked { return .speed(axis:speedAxis,dx:dx,dy:dy) }
        }
        guard canZoom,pinching || moving || (startedZoomed && distance >= slop) else { return .waiting }
        // Moving parallel fingers must not drift in scale or trigger fill snap.
        let factor = pinching ? sample.radius / (wasPinching ? applied.radius : first.radius) : 1
        guard factor.isFinite,factor > 0 else { return .waiting }
        defer { applied = sample; moving = true }
        return .transform(anchor:applied,dx:sample.x-applied.x,dy:sample.y-applied.y,factor:factor)
    }
    func chapterFraction(elapsed:Double,width:Double) -> Double? {
        guard !moving,!pinching,!speedLocked,maxTravel < slop*1.5,(0...0.260).contains(elapsed),
              width.isFinite,width > 0,Chapter.tapSide(first.x/width) != nil else { return nil }
        return first.x/width
    }
}

enum TwoFingerRate {
    // VideoPlayerZoomGestureModifier samples playback speed when the axis
    // actually wins, not when the second finger first touches the surface.
    struct Session {
        private(set) var start:Float?
        private(set) var last:Float?
        private let rates:[Float]
        init(rates:[Float]) { self.rates = rates }
        mutating func change(current:Float,axis:Int,x:Double,y:Double,width:Double,height:Double) -> Float? {
            guard let target = TwoFingerRate.target(start ?? current,axis:axis,x:x,y:y,width:width,height:height,
                                                     locked:true,rates:rates) else { return nil }
            if start == nil { start = current }
            if let last,abs(last-target) <= 0.001 { return nil }
            last = target
            return target
        }
    }
    static func target(_ original:Float, axis:Int, x:Double, y:Double, width:Double, height:Double,
                       locked:Bool = false, rates:[Float] = Pai.speeds) -> Float? {
        guard axis == 1 || axis == 2,x.isFinite,y.isFinite,width.isFinite,height.isFinite,width > 0,height > 0,
              original.isFinite,original > 0,rates.allSatisfy({ $0.isFinite && $0 > 0 }),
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
    static let displayOrder:[Self] = [.stop,.ordered,.repeatOne,.loop,.automatic]
    static let key = "completionChoice"
    static func current(_ prefs:UserDefaults = .standard) -> Self {
        Self(rawValue:prefs.integer(forKey:key)) ?? .automatic
    }
    var compact:String {
        switch self {
        case .stop:return "暂停"
        case .ordered:return "顺播"
        case .repeatOne:return "单循"
        case .loop:return "列循"
        case .automatic:return "连播"
        }
    }
    var symbol:String {
        switch self {
        case .stop:return "pause.circle"
        case .ordered:return "text.line.first.and.arrowtriangle.forward"
        case .repeatOne:return "repeat.1"
        case .loop:return "repeat"
        case .automatic:return "play.rectangle.on.rectangle"
        }
    }
    static func autoList(external:Bool,parts:Bool,list:Bool) -> Bool { external ? list : parts }
    var title:String {
        switch self {
        case .automatic: return "自动连播"
        case .stop: return "播完暂停"
        case .ordered: return "顺序播放"
        case .repeatOne: return "单个循环"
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
    // FullscreenDoubleTapPolicy: disabling side seeking must leave
    // the ordinary double-tap play/pause action intact.
    static let choices = [5,10,15,30,60]
    static func seconds(_ selected:Int,legacy:Int) -> Int {
        if choices.contains(selected) { return selected }
        return (5...60).contains(legacy) ? legacy : 10
    }
    static func route(custom:Bool,full:Bool,seekEnabled:Bool) -> Bool {
        custom || (full && seekEnabled)
    }
    // VideoPlaybackUseCase.shouldPauseForPlaybackToggle and FullscreenDoubleTapPolicy.
    static func shouldPause(intended:Bool,playing:Bool,buffering:Bool) -> Bool {
        intended && (playing || buffering)
    }
    static func action(x:Double,seekEnabled:Bool,intended:Bool,playing:Bool,buffering:Bool,
                       backward:Int,forward:Int,legacy:Int) -> Self {
        guard seekEnabled,shouldPause(intended:intended,playing:playing,buffering:buffering),x.isFinite else { return .toggle }
        if x < 0.3 { return .seek(-seconds(backward,legacy:legacy)) }
        if x > 0.7 { return .seek(seconds(forward,legacy:legacy)) }
        return .toggle
    }
}

// VideoPlayerSectionPolicy.kt and FullscreenPlayerOverlay.kt
// VideoPlayerSectionPolicy (697). Use the same displacement for the
// hint and the release action. Returning follows the normal page back path.
struct PlayerWindowSwipe:Equatable {
    enum Action:Equatable { case enter,portrait,exit,back }
    struct Hint:Equatable {
        let action:Action
        let progress:Double
        let commit,up:Bool
        var title:String {
            switch action {
            case .enter:return "进入全屏"
            case .portrait:return "进入竖屏全屏"
            case .exit:return "退出全屏"
            case .back:return "返回上一页"
            }
        }
    }
    let key:String
    let full,portrait,center,inline,reverse,minimize:Bool
    var available:Bool {
        center || (!full && (inline || (minimize && !reverse)))
    }
    func hint(_ drag:Double) -> Hint? {
        guard drag.isFinite,drag != 0 else { return nil }
        let distance = full != reverse ? drag : -drag
        if distance > 0,center || (!full && inline) {
            let action:Action = full ? .exit : (portrait ? .portrait : .enter)
            return Hint(action:action,progress:min(1,distance/50),commit:distance > 50,up:drag < 0)
        }
        if !full,!reverse,minimize,drag > 0 {
            return Hint(action:.back,progress:min(1,drag/64),commit:drag >= 64,up:false)
        }
        return nil
    }
}

// A new single-finger session starts only on a fresh down in the unscaled
// viewport. Never use the last remaining finger of a pinch as the origin.
struct ViewportSwipe {
    let key:String
    let x,y,width,height:Double
    let switchEpisodes:Bool
    let window:PlayerWindowSwipe?
    private(set) var windowClaimed = false
    private(set) var mode:ScreenDrag?
    private(set) var invalid = false
    init?(key:String,x:Double,y:Double,width:Double,height:Double,switchEpisodes:Bool = false,
          window:PlayerWindowSwipe? = nil) {
        guard !key.isEmpty,ScreenDrag.accepts(x:x,y:y,width:width,height:height) else { return nil }
        if let window {
            guard window.key == key else { return nil }
            if !window.full && (!window.available || !ScreenDrag.center(x:x,width:width)) { return nil }
        }
        self.window = window
        self.switchEpisodes = switchEpisodes
        self.key = key
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
    mutating func update(key:String?,x:Double,y:Double,width:Double,height:Double,touches:Int,
                         context:PlayerWindowSwipe? = nil) -> ScreenDrag? {
        guard !invalid,touches == 1,key == self.key,width == self.width,height == self.height,
              x.isFinite,y.isFinite,mode != nil || window == context else {
            invalid = true
            mode = nil
            windowClaimed = false
            return nil
        }
        if let mode { return mode }
        if windowClaimed { return nil }
        let dx = x-self.x,dy = y-self.y
        guard hypot(dx,dy) >= 8 else { return nil }
        let existing = ScreenDrag.mode(x:self.x,width:width,dx:dx,dy:dy,switchEpisodes:switchEpisodes)
        // Never promote the existing fullscreen seek/level actions to inline.
        // In fullscreen, episode switching, horizontal seeking and the two
        // edge controls all get first refusal before the center gesture.
        if let existing {
            if window?.full == false { invalid = true; return nil }
            mode = existing
        } else if let window,ScreenDrag.center(x:self.x,width:width),abs(dy) >= abs(dx)*1.2 {
            windowClaimed = window.hint(dy) != nil
            if !windowClaimed { invalid = true }
        }
        return mode
    }
}

// VideoPlayerSectionPolicy uses logical points, independent of output zoom.
struct EpisodeSwipeMotion {
    let offset:Double
    let progress:Double
    let commit:Bool
    init(drag:Double,height:Double,hasTarget:Bool) {
        guard drag.isFinite,height.isFinite,height > 0,drag != 0 else {
            offset = 0; progress = 0; commit = false
            return
        }
        let threshold = max(56,height * 0.20)
        progress = min(1,abs(drag)/threshold)
        commit = hasTarget && abs(drag) >= threshold
        if hasTarget { offset = max(-height,min(height,drag)) }
        else {
            let limit = height * 0.08
            let distance = limit * (1 - exp(-abs(drag) * 0.22 / limit))
            offset = drag < 0 ? -distance : distance
        }
    }
}

// VideoPlayerSection.detectDragGesturesAfterLongPress and
// shouldEnableLongPressSpeedGesture. A hold belongs to one touch on one item.
enum InlineRate {
    static func permits(input:Bool,fullscreen:Bool,picture:Bool,locked:Bool,multiple:Bool,
                        ready:Bool,live:Bool,audioOnly:Bool,blocked:Bool) -> Bool {
        input && !fullscreen && !picture && !locked && !multiple && ready && !live && !audioOnly && !blocked
    }
    static func begins(key:String?,current:String?,playing:Bool,buffering:Bool,held:Bool,
                       x:Double,y:Double,width:Double,height:Double) -> Bool {
        guard let key,!key.isEmpty,key == current,playing,!buffering,!held else { return false }
        return ScreenDrag.accepts(x:x,y:y,width:width,height:height)
    }
}

enum ScreenDrag:Equatable {
    case seek, volume, shade, episode
    static func center(x:Double,width:Double) -> Bool {
        width.isFinite && width > 0 && x >= width * 0.3 && x <= width * 0.7
    }
    static func accepts(x:Double,y:Double,width:Double,height:Double) -> Bool {
        guard width.isFinite,height.isFinite,width > 0,height > 0 else { return false }
        let edge = min(width / 2,48)
        let scale = min(1,height * 0.5 / 104)
        return x >= edge && x < width-edge && y >= 48*scale && y <= height-56*scale
    }
    static func mode(x:Double,width:Double,dx:Double,dy:Double,switchEpisodes:Bool = false) -> Self? {
        guard width > 0,width.isFinite,x.isFinite,dx.isFinite,dy.isFinite else { return nil }
        if x < width * 0.3 { return abs(dy) > abs(dx) ? .shade : nil }
        if x > width * 0.7 { return abs(dy) > abs(dx) ? .volume : nil }
        if switchEpisodes,abs(dy) >= 1,abs(dy) >= abs(dx)*1.2 { return .episode }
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
            let tenths = (Double(start)*10).rounded(.toNearestOrEven)
            let change = (max(0,abs(dx)-18)/6).rounded(.towardZero)
            return Float(max(5,min(max(50,tenths),tenths + (dx < 0 ? -change : change)))) / 10
        }
        var values:[Float] = [0.5,0.75,1,1.25,1.5,2,2.5,3,4,5]
        if start > 5.01 { values.append(start) }
        let index = values.indices.min(by:{ abs(values[$0]-start) < abs(values[$1]-start) }) ?? 5
        return values[max(0,min(values.count-1,index + Int(max(-10,min(10,dx/44)))))]
    }
    static func lock(startY:Double,y:Double,height:Double,inline:Bool = false) -> Bool {
        guard height.isFinite,height > 0,startY.isFinite,y.isFinite,abs(y-startY) >= (inline ? 72 : 24) else { return false }
        let zone = min(inline ? 36 : 96,height/4)
        return y <= zone || y >= height-zone
    }
    static func unlock(startX:Double,width:Double,dy:Double,elapsed:Double,inline:Bool = false) -> Bool {
        width.isFinite && width > 0 && startX.isFinite && startX >= width/2 && startX <= width &&
            dy.isFinite && dy >= (inline ? 72 : 24) && elapsed.isFinite && elapsed >= 1
    }
}

// GestureLevelOverlay, PlayerFeedbackGlass and VideoPlayerGestureFeedback (675).
// GestureLevelOverlay / GlassGestureLevelHapticPolicy / Md3GestureLevelHapticPolicy.
// One drag owns its samples. Only the number is rounded for glass feedback.
struct PlayerGestureLevel:Sendable {
    enum Kind:Sendable,Equatable {
        case volume,brightness
        // FullscreenTools dims the picture locally. Keep the last 10% visible.
        var minimum:Double { self == .brightness ? 0.10 : 0 }
    }
    enum Pulse:Equatable,Sendable { case tick,major,boundary }
    static let last = 20
    static let majorStep = 4
    struct Tick:Sendable {
        let offset,width,height,alpha:Double
        let major:Bool
    }
    static func tick(_ index:Int,level:Double) -> Tick? {
        guard (0...last).contains(index),level.isFinite else { return nil }
        let delta = Double(index)/Double(last) - min(1,max(0,level))
        let offset = delta / 0.23
        let distance = abs(offset)
        guard distance < 1 else { return nil }
        let major = index.isMultiple(of:majorStep)
        let active = min(1,max(0,(0.012-delta)/0.024))
        let near = max(0,1-distance/0.32)
        let center = near*near*(3-2*near)
        let fade = (cos(Double.pi * max(0,distance-0.30)/0.70)+1)/2
        let alpha = ((major ? 0.52 : 0.34) + 0.20*center + 0.14*active)*fade
        let height = major ? 0.90-0.12*distance : 0.36-0.06*distance+0.26*center
        return Tick(offset:offset,width:(major ? 1.75 : 1.5)*(1+0.16*center),height:height,
                    alpha:alpha,major:major)
    }

    private var kind:Kind?
    private var glass = false
    private var previous:Double?
    private var latched:Double?
    private var lastCrossed = -1
    private var pulseIndex = -1
    private var pulseTime:Int?
    mutating func sample(_ progress:Double,kind:Kind,glass:Bool,ms:Int) -> Pulse? {
        guard progress.isFinite,ms >= 0 else { self = Self(); return nil }
        if self.kind != kind || self.glass != glass {
            self = Self()
            self.kind = kind
            self.glass = glass
        }
        let clamped = min(1,max(kind.minimum,progress))
        let current = glass ? clamped : Double(PlayerFeedback.percentage(clamped))/100
        let limit = current == kind.minimum || current == 1
        let from = previous
        previous = current
        guard let from else {
            latched = limit ? current : nil
            return nil
        }
        guard current != from else { return nil }
        if current >= kind.minimum+0.03 && current <= 0.97 { latched = nil }
        if limit {
            guard latched != current else { return nil }
            latched = current
            lastCrossed = Int((current * Double(Self.last)).rounded())
            pulseIndex = glass ? lastCrossed : PlayerFeedback.percentage(current)
            pulseTime = ms
            return .boundary
        }
        let up = current > from
        if !glass {
            // shouldTriggerGesturePercentHaptic counts arrivals, including downward arrivals.
            let a = PlayerFeedback.percentage(from), b = PlayerFeedback.percentage(current)
            let crossed = up ? a/5 != b/5 : max(0,a-1)/5 != max(0,b-1)/5
            guard crossed else { return nil }
            if let pulseTime,abs(b-pulseIndex) < 5 || ms-pulseTime < 70 { return nil }
            pulseTime = ms
            pulseIndex = b
            return .tick
        }
        let position = current * Double(Self.last)
        let index = Int(position.rounded(up ? .down : .up))
        let mark = Double(index)/Double(Self.last)
        guard index != lastCrossed,up ? mark > from : mark < from else { return nil }
        // Consume suppressed crossings too. No delayed event may fire after release.
        lastCrossed = index
        let step = Self.majorStep
        let majorIndex = (up ? index : index+step-1)/step*step
        let majorMark = Double(majorIndex)/Double(Self.last)
        let major = up ? majorMark > from : majorMark < from
        let interval = major || abs(index-pulseIndex) > 1 ? 44 : 64
        if let pulseTime,ms-pulseTime < interval { return nil }
        pulseIndex = index
        pulseTime = ms
        return major ? .major : .tick
    }
}

// VideoPlayerSectionPolicy.resolveLongPressSlideAxisAndDrag. Each accepted
// hold owns its axis, measured from the original long press in points.
struct LongPressSlide:Equatable,Sendable {
    enum Axis:Equatable,Sendable { case none,horizontal,vertical }
    private(set) var axis = Axis.none
    private(set) var sliding = false
    static let threshold = 12.0
    static let applicationDelay = 0.055
    static let hapticDelay = 0.045
    static func anchor(_ rate:Float) -> Bool {
        [Float(0.5),1,1.5,2,2.5,3,4,5].contains { abs($0-rate) < 0.02 }
    }
    mutating func displacement(dx:Double,dy:Double,lockable:Bool) -> Double? {
        guard dx.isFinite,dy.isFinite else { return nil }
        let x = abs(dx),y = abs(dy),edge = Self.threshold
        if lockable {
            // Preserve the last deliberate horizontal rate when the thumb
            // turns towards the lock zone, even before it reaches the edge.
            switch axis {
            case .horizontal:if y > x { return nil }
            case .vertical:axis = .none; return nil
            case .none:
                guard x >= edge,x > y else { return nil }
                axis = .horizontal
            }
        } else if axis == .none {
            let longest = max(x,y)
            guard longest >= edge else { return nil }
            if x >= 1.15*y { axis = .horizontal }
            else if y >= 1.15*x { axis = .vertical }
            else if longest >= edge*1.6 { axis = x >= y ? .horizontal : .vertical }
            else { return nil }
        }
        return axis == .vertical ? -dy : dx
    }
    mutating func target(dx:Double,dy:Double,lockable:Bool,mode:Int,base:Float) -> Float? {
        guard mode == 1 || mode == 2,
              let delta = displacement(dx:dx,dy:dy,lockable:lockable) else { return nil }
        let result = ScreenDrag.temporaryRate(delta,base:base,mode:mode)
        if abs(delta) > 18 || abs(result-base) > 0.001 { sliding = true }
        return result
    }
}

// SettingsModels and PlayerLongPressSpeedHint. Only the background takes
// the alpha preference. Keep the digits and VoiceOver value readable.
enum SpeedHint {
    static let styleKey = "long_press_speed_hint_style"
    static let slideShownKey = "long_press_speed_slide_hint_shown"
    static let slideHintMilliseconds = 1600
    enum Style:String,Sendable { case ring,pill }
    static func style(_ value:String?) -> Style { value.flatMap(Style.init(rawValue:)) ?? .ring }
    static func sweep(_ speed:Float) -> Double {
        guard speed.isFinite else { return 0.1 }
        let value = Double(min(5,max(0.5,speed)))
        if value <= 1 { return 0.1 + (value-0.5)*0.3 }
        if value <= 2 { return 0.25 + (value-1)*0.25 }
        if value <= 3 { return 0.5 + (value-2)*0.22 }
        return min(1,0.72 + (value-3)*0.14)
    }
    static func label(_ speed:Float,style:Style) -> String {
        let safe:Float = speed.isFinite && speed > 0 ? speed : 1
        let scaled = Int(exactly:(safe*100).rounded(.toNearestOrEven)) ?? 100
        let units = scaled/100,fraction = scaled%100
        if fraction == 0 { return style == .ring ? "\(units)x" : "\(units).0x" }
        if fraction%10 == 0 { return "\(units).\(fraction/10)x" }
        return "\(units)." + (fraction < 10 ? "0" : "") + "\(fraction)x"
    }
    static func slideCaption(lockable:Bool) -> String {
        lockable ? "左右调速 · 拖至边缘锁定" : "上下 / 左右滑动调速"
    }
    static func consumeSlideHint(temporary:Bool,locked:Bool,mode:Int,
                                 _ prefs:UserDefaults = .standard) -> Bool {
        guard temporary,!locked,mode == 1 || mode == 2,!prefs.bool(forKey:slideShownKey) else { return false }
        prefs.set(true,forKey:slideShownKey)
        return true
    }
    static let hiddenKey = "longPressSpeedHintHidden"
    static let scaleKey = "longPressSpeedHintScale"
    static let alphaKey = "longPressSpeedHintAlpha"
    static let sizes = 0.8...1.5
    static let alphas = 0.3...1.0
    static func scale(_ value:Double) -> Double {
        value.isFinite ? min(sizes.upperBound,max(sizes.lowerBound,value)) : 1
    }
    static func alpha(_ value:Double) -> Double {
        value.isFinite ? min(alphas.upperBound,max(alphas.lowerBound,value)) : 0.5
    }
    static func tint(_ value:Double) -> Double {
        min(0.90,max(0.32,alpha(value)*1.12))
    }
}

// Only the ordinary online video surface asks to enable speed locking.
// The acknowledgement belongs to the device, dismissal to one press.
struct SpeedLockGuide {
    static let shownKey = "longPressSpeedLockHintShown"
    static let closeKey = "longPressSpeedHintCloseEnabled"
    static let duration = 5
    enum Action:Equatable {
        case offer(UUID),hide(UUID),unlock(UUID)
    }
    private(set) var token:UUID?
    private(set) var dismissed = false
    private var requested = false
    private var released = false

    mutating func begin(ordinary:Bool,_ prefs:UserDefaults = .standard) {
        // A second hold during the five-second message defers that message
        // until the next release. It must invalidate the previous buttons.
        let deferred = requested
        self = Self()
        token = UUID()
        guard ordinary,!prefs.bool(forKey:"holdLock"),
              deferred || !prefs.bool(forKey:Self.shownKey) else { return }
        requested = true
        prefs.set(true,forKey:Self.shownKey)
    }
    mutating func end(locked:Bool) -> UUID? {
        guard let token,!released else { return nil }
        released = true
        if locked { requested = false; return nil }
        if requested { return token }
        self = Self()
        return nil
    }
    func action(pressing:Bool,locked:Bool,temporary:Bool,picture:Bool,bangumi:Bool,
                _ prefs:UserDefaults = .standard) -> Action? {
        guard let token,!picture else { return nil }
        if requested,released,!pressing,!locked,!prefs.bool(forKey:"holdLock") { return .offer(token) }
        guard !prefs.bool(forKey:SpeedHint.hiddenKey) else { return nil }
        if locked,bangumi,released { return .unlock(token) }
        guard pressing,!locked,!released,temporary,!dismissed,prefs.bool(forKey:Self.closeKey) else { return nil }
        return .hide(token)
    }
    mutating func hide(_ id:UUID) {
        if id == token,!released { dismissed = true }
    }
    mutating func expire(_ id:UUID) {
        if released,requested,id == token { self = Self() }
    }
    mutating func answer(_ id:UUID,enable:Bool,_ prefs:UserDefaults = .standard) {
        guard id == token,requested,released else { return }
        if enable { prefs.set(true,forKey:"holdLock") }
        prefs.set(true,forKey:Self.shownKey)
        self = Self()
    }
}

enum PlayerFeedback: Equatable, Sendable {
    case volume(Int,muted:Bool,raw:Double? = nil)
    case brightness(Int,raw:Double? = nil)
    var brightnessMeter:Bool {
        if case .brightness = self { return true }
        return false
    }
    case speed(Float,temporary:Bool,lockable:Bool,sliding:Bool = false)
    case fingerSpeed(Float,axis:Int)
    case message(String,String)

    var usesSpeedHint:Bool {
        if case .speed = self { return true }
        return false
    }
    var fingerAdjusting:Bool {
        if case .fingerSpeed = self { return true }
        return false
    }
    func visible(hidden:Bool,picture:Bool) -> Bool {
        switch self {
        case .speed: return !hidden && !picture
        case .fingerSpeed: return !picture
        default: return true
        }
    }

    static func percentage(_ level:Double) -> Int {
        guard level.isFinite else { return 0 }
        return Int((min(1,max(0,level))*100).rounded())
    }
    var compactSpeed:Bool {
        if case .speed(_,true,_,_) = self { return true }
        return false
    }
    static func speaker(_ level:Int) -> String {
        switch level {
        case ...0: return "speaker.slash.fill"
        case 1...25: return "speaker.wave.1.fill"
        case 26...60: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
    static func rollDuration(previous:Double,current:Double,elapsed:Double,step:Double,reduced:Bool) -> Double {
        guard !reduced,previous != current,previous.isFinite,current.isFinite else { return 0 }
        // Upstream starts a rapid change at 72% of the 95 ms transition.
        return elapsed < 0.04 || abs(current - previous) > step + 0.00001 ? 0.0266 : 0.095
    }
    var icon:String {
        switch self {
        case .volume(let n,let muted,_): return Self.speaker(muted ? 0 : n)
        case .brightness(let n,_): return n > 50 ? "sun.max.fill" : "sun.min.fill"
        case .speed(let rate,let temporary,_,_): return temporary ? (rate < 0.99 ? "backward.fill" : "forward.fill") : "speedometer"
        case .fingerSpeed(_,let axis): return axis == 1 ? "arrow.up.arrow.down" : "arrow.left.arrow.right"
        case .message(_,let symbol): return symbol
        }
    }
    var label:String {
        switch self {
        case .volume(_,let muted,_): return muted ? "静音" : "音量"
        case .brightness: return "画面亮度"
        case .speed(_,let temporary,let lockable,_): return temporary ? (lockable ? "滑至边缘锁速" : "临时倍速") : "播放倍速"
        case .fingerSpeed(_,let axis): return axis == 1 ? "双指上下调速" : "双指左右调速"
        case .message(let text,_): return text
        }
    }
    var number:Double? {
        switch self {
        case .brightness(let n,_),.volume(let n,_,_): return Double(n)
        case .speed(let value,_,_,_),.fingerSpeed(let value,_): return Double(value)
        case .message: return nil
        }
    }
    var text:String {
        switch self {
        case .brightness(let n,_),.volume(let n,_,_): return "\(n)%"
        case .speed(let value,_,_,_),.fingerSpeed(let value,_): return String(format:"%g×",value)
        case .message: return ""
        }
    }
    var meter:Double? {
        switch self {
        case .brightness(let value,let raw),.volume(let value,_,let raw):
            if let raw,raw.isFinite { return max(0,min(1,raw)) }
            return Double(max(0,min(100,value)))/100
        default: return nil
        }
    }
}

// PlaybackSpeedPolicy.kt. Persist a normalized list and always keep 1× available.
// WeakNetworkQualityDegradeBanner + WeakNetworkPromptLearningPolicy.
// Uptime drives playback samples. Only the per-network cooldown uses wall time.
struct WeakPlayback {
    enum Link:String,Sendable { case wifi,cellular }
    enum Outcome { case accepted,manual,dismissed,recovered }
    enum Reason:Equatable,Sendable { case long,frequent(Int) }
    struct Scope:Equatable,Sendable {
        let session:UUID
        let media:String
        let quality:Int
        let link:Link
    }
    struct Offer:Equatable,Sendable {
        let scope:Scope
        let quality:Int
        let reason:Reason
        var id = UUID()
        func valid(_ current:Scope?,choices:[Int]) -> Bool {
            current == scope && WeakPlayback.lower(scope.quality,choices) == quality
        }
    }
    // resolveLowerQualityTarget. iOS exposes actual playable DASH tracks,
    // not the larger list of advertised qualities.
    static func lower(_ current:Int,_ choices:[Int]) -> Int? {
        choices.filter { $0 > 0 && $0 < current }.max()
    }
    struct Learning:Codable,Equatable {
        private(set) var score = 0
        private(set) var strikes = 0
        private(set) var cooldown:TimeInterval = 0
        var profile:(minimum:Int,long:Int,window:Int,count:Int,total:Int) {
            switch score {
            case ...(-2): return (1000,5500,45000,2,3200)
            case -1: return (1100,6500,45000,3,3800)
            case 0: return (1200,7500,45000,3,4500)
            case 1...2: return (1500,9500,45000,3,6000)
            case 3...4: return (1800,12000,50000,4,8000)
            default: return (2200,15000,60000,5,11000)
            }
        }
        mutating func record(_ result:Outcome,now:TimeInterval) {
            switch result {
            case .accepted,.manual:
                score = max(-2,score - (result == .accepted ? 2 : 1))
                strikes = 0
                cooldown = 0
            case .dismissed,.recovered:
                score = min(6,score + (result == .dismissed ? 2 : 1))
                strikes = min(5,strikes+1)
                let minutes = [5,15,30,60][min(3,strikes-1)]
                cooldown = now + Double(minutes * (result == .dismissed ? 120 : 60))
            }
        }
        static func load(_ link:Link,_ defaults:UserDefaults = .standard) -> Self {
            guard let data = defaults.data(forKey:"weakPlayback."+link.rawValue),
                  let value = try? JSONDecoder().decode(Self.self,from:data),
                  (-2...6).contains(value.score),(0...5).contains(value.strikes),value.cooldown.isFinite else { return Self() }
            return value
        }
        func save(_ link:Link,_ defaults:UserDefaults = .standard) {
            if let data = try? JSONEncoder().encode(self) { defaults.set(data,forKey:"weakPlayback."+link.rawValue) }
        }
    }
    private struct Stall {
        var end:Int
        var duration:Int
    }
    private var history:[Stall] = []
    private var active:Int?
    private var graceUntil = 0
    private var playingSince:Int?
    private var lastStall:Int?
    private var previous:Int?
    private var ready = false
    private(set) var dismissed = false
    mutating func dismiss() { self = Self(); dismissed = true }
    mutating func transition(_ now:Int,seek:Bool = false) {
        active = nil
        playingSince = nil
        ready = false
        graceUntil = max(graceUntil,now + (seek ? 1800 : 1500))
    }
    func recovered(_ now:Int) -> Bool {
        guard let start = playingSince else { return false }
        return now-start >= 8000
    }
    func recent(_ now:Int) -> Bool {
        guard let lastStall else { return false }
        return (0...20000).contains(now-lastStall)
    }
    // Keep an ongoing stall out of the settled history until READY. Preview
    // the merged record on every poll so no tick can count its duration twice.
    mutating func sample(_ now:Int,waiting:Bool,forward:Double,learning:Learning) -> Reason? {
        guard !dismissed else { return nil }
        if let previous,now-previous > 2000 || now < previous { transition(now) }
        previous = now
        if waiting {
            playingSince = nil
            guard ready,now >= graceUntil else { ready = false; active = nil; return nil }
            guard forward.isFinite,(0...2.5).contains(forward) else { active = nil; return nil }
            if active == nil { active = now }
            lastStall = now
        } else {
            ready = true
            if playingSince == nil { playingSince = now }
        }
        guard let start = active else { return nil }
        if !waiting { active = nil }
        let duration = now-start
        let profile = learning.profile
        guard duration >= profile.minimum else { return nil }
        history.removeAll { now-$0.end > profile.window }
        var records = history
        var record = Stall(end:now,duration:duration)
        if let last = records.last,start-last.end <= 1500 {
            record.duration += last.duration
            records.removeLast()
        }
        records.append(record)
        if !waiting { history = records }
        if duration >= profile.long { return .long }
        guard records.count >= profile.count,records.reduce(0,{ $0+$1.duration }) >= profile.total else { return nil }
        return .frequent(records.count)
    }
}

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
    // PlaybackSpeedPolicy.resolvePlaybackSpeedOptions. Only the first, unsaved
    // menu includes legacy selections. An explicit menu never revives a deletion.
    static func options(_ saved:String,_ defaults:UserDefaults = .standard) -> [Float] {
        guard saved.isEmpty else { return list(saved) }
        let legacy = ["initialRate","recentRate"].compactMap { key -> Float? in
            let value = defaults.float(forKey:key)
            guard value.isFinite,(0.1...8).contains(value) else { return nil }
            return (value*100).rounded()/100
        }
        return Set(Pai.speeds + legacy).sorted()
    }
    static func menu(_ defaults:UserDefaults = .standard) -> [Float] {
        options(defaults.string(forKey:"rateOptions") ?? "",defaults)
    }
    // QualityMenu.resolveSpeedSelectionMenuOptions. A temporary rate belongs
    // in the visible menu only, never in the saved menu or gesture steps.
    static func display(_ options:[Float],current:Float) -> [Float] {
        guard current.isFinite,(0.1...8).contains(current),!options.contains(current) else { return options }
        return (options + [current]).sorted()
    }
    static func nearest(_ value:Float,in options:[Float]) -> Float {
        let target:Float = value.isFinite ? value : 1
        return options.min { abs($0-target) < abs($1-target) } ?? 1
    }
    private static func selected(_ key:String,_ defaults:UserDefaults,in choices:[Float]) -> Float {
        guard defaults.object(forKey:key) != nil else { return 1 }
        return nearest(defaults.float(forKey:key),in:choices)
    }
    // PlayerSettingsStore.reconcilePlaybackSpeedSelections. Keep a missing
    // last selection absent and leave the independent hold speed untouched.
    static func reconcile(_ defaults:UserDefaults = .standard) {
        let choices = menu(defaults)
        for key in ["initialRate","recentRate"] where defaults.object(forKey:key) != nil {
            let value = selected(key,defaults,in:choices)
            defaults.set(Double((value*100).rounded())/100,forKey:key)
        }
    }
    static func saveMenu(_ choices:[Float],_ defaults:UserDefaults = .standard) {
        defaults.set(encode(Set(choices + [1]).sorted()),forKey:"rateOptions")
        reconcile(defaults)
    }
    // PlaybackSpeedPreferenceControl.LONG_PRESS_SPEED_PRESETS and parseLongPressSpeedInput.
    static let holdPresets:[Float] = [1.5,2,3,4,6,8]
    static func parseHold(_ input:String) -> Float? {
        guard let value = parse(input),value >= 1 else { return nil }
        return value
    }
    static func hold(_ value:Float) -> Float {
        guard value.isFinite else { return 2 }
        return (min(8,max(1,value))*100).rounded()/100
    }
    // SettingsManager.setLastPlaybackSpeed gates writes separately from
    // resolvePreferredPlaybackSpeed. Never change the existing saved value
    // during a session-only adjustment, a long press or an audio fallback.
    static func record(_ value:Float,explicit:Bool,_ defaults:UserDefaults = .standard) {
        guard defaults.object(forKey:ListenOrderPolicy.rememberKey) as? Bool != false,
              value.isFinite,(0.1...8).contains(value) else { return }
        let choices = menu(defaults)
        guard explicit || (defaults.bool(forKey:"rememberRate") && choices.contains(value)) else { return }
        let resolved = nearest(value,in:choices)
        defaults.set(Double((resolved*100).rounded())/100,forKey:"recentRate")
    }
    static func preferred(_ defaults:UserDefaults = .standard) -> Float {
        let key = defaults.bool(forKey:"rememberRate") ? "recentRate" : "initialRate"
        return selected(key,defaults,in:menu(defaults))
    }
}

struct HeldRate:Equatable {
    // A delayed slide or teardown may arrive after a new hold on the same
    // item. Keep this identity across slide steps and the committed lock.
    private(set) var token:UUID?
    func owns(_ id:UUID?) -> Bool { id != nil && token == id }
    private(set) var previous:Float?
    private(set) var locked = false
    private(set) var pressing = false
    private var attempted:Float?
    mutating func begin(_ rate:Float) {
        if previous == nil { previous = rate; token = UUID() }
        pressing = true
        attempted = nil
    }
    mutating func lock() { locked = previous != nil }
    // VideoPlayerSectionEffects observes changes, not every display tick.
    // Don't fight a decoder that cannot sustain the selected rate.
    mutating func shouldRestore(observed:Float,desired:Float) -> Bool {
        guard locked,!pressing,observed.isFinite,desired.isFinite,
              observed > 0,(0.5...8).contains(desired),abs(observed-desired) > 0.001 else {
            attempted = nil
            return false
        }
        if let attempted,abs(attempted-observed) <= 0.001 { return false }
        attempted = observed
        return true
    }
    mutating func release(force:Bool = false) -> Float? {
        pressing = false
        guard !locked || force else { return nil }
        let saved = previous
        self = HeldRate()
        return saved
    }
}

// VideoPlayerSectionHosts, VideoPlayerSectionPolicy.shouldPauseDanmakuForTransition
// and SharedTransitionProvider.shouldKeepPlayerDanmakuWorkForReturn.
struct BulletHostState:Equatable,Sendable {
    var covered = false
    var background = false
    var dragging = false
    var removing = false
    var returning:Bool { dragging || removing }
    enum Work:String { case hidden, still, running }
    func work(visible:Bool,firstFrame:Bool,playing:Bool,buffering:Bool,picture:Bool,audio:Bool) -> Work {
        guard visible,!covered,!background,!picture,!audio else { return .hidden }
        // SwiftUI keeps a single AVKit host during the interactive return.
        // Only a return without a live video frame suspends that timeline.
        if returning && !firstFrame { return .still }
        return playing && !buffering ? .running : .still
    }
}

// Keep the ordinary text and its hit rectangles in the same area. Advanced
// tracks have authored video coordinates and must not move with the controls.
struct BulletChrome:Equatable,Sendable {
    var top = 0.0
    var bottom = 0.0
    // An outgoing control stack may coexist with its persistent replacement
    // for one transition frame. They occupy the same edge.
    func reserving(top upper:CGFloat,bottom lower:CGFloat) -> Self {
        Self(top:max(top,upper),bottom:max(bottom,lower))
    }
    func canvas(_ size:CGSize) -> CGRect {
        let available = band(size.height)
        guard size.width.isFinite,size.width > 0,available.height > 0 else { return .zero }
        return CGRect(x:0,y:available.top,width:size.width,height:available.height)
    }
    struct Band:Equatable {
        let top,bottom:Double
        var height:Double { bottom-top }
        func center(_ wanted:Double,textHeight:Double) -> Double? {
            guard textHeight > 0,textHeight <= height,textHeight.isFinite,wanted.isFinite else { return nil }
            return min(bottom-textHeight/2,max(top+textHeight/2,wanted))
        }
    }
    func band(_ height:Double) -> Band {
        let limit = height.isFinite ? max(0,height) : 0
        let start = top.isFinite ? min(limit,max(0,top)) : 0
        return Band(top:start,bottom:max(start,limit-(bottom.isFinite ? max(0,bottom) : 0)))
    }
}
