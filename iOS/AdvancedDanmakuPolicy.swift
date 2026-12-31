// GPL-3.0 · DanmakuPlaybackSyncPolicy, AdvancedDanmakuOverlay,
// SpecialDanmakuThermalPolicy (BiliPai 687).
import Foundation
import CoreGraphics


// DanmakuSettingsPolicy, DanmakuConfig and BasScenePainter (BiliPai 697).
// This is a typeface setting. A bullet's cloud weight belongs to filtering.
enum DanmakuTypeface {
    static let standard = 5
    static func level(_ preference:Int,bold:Bool = false) -> Int {
        min(9,max(bold ? 7 : 1,preference))
    }
    enum Family:Sendable,Equatable {
        case sans,serif,monospaced,condensed
        init(_ name:String?) {
            // Resolve the authored family once, before the first frame. Never
            // look up fonts on the network or treat a BAS value as a file.
            switch name?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() ?? "" {
            case "serif": self = .serif
            case "monospace","serif-monospace": self = .monospaced
            case "sans-serif-condensed": self = .condensed
            default: self = .sans // includes SimHei and the button default
            }
        }
    }
    // The same rounded width is used by the glyph layer, child transforms
    // and button hit map. Preserve the caller's existing drawing limits.
    static func layout(_ metrics:CGSize) -> CGSize {
        CGSize(width:max(1,metrics.width.rounded(.up)),height:metrics.height)
    }
}

// BasScenePainter uses AndroidX PathParser for BAS d strings. Keep these
// commands local to BAS: do not expand the XML mask parser's accepted input.
private struct BasPathData {
    enum Invalid:Error { case path }
    let bytes:[UInt8]
    var i = 0
    var remaining = 512
    let path = CGMutablePath()
    var byte:UInt8 { i < bytes.count ? bytes[i] : 0 }
    var digit:Bool { byte >= 48 && byte <= 57 }
    mutating func spaces() {
        while byte == 32 || byte == 9 || byte == 10 || byte == 13 { i += 1 }
    }
    mutating func separator() {
        spaces()
        if byte == 44 { i += 1; spaces() }
    }
    mutating func number() throws -> CGFloat {
        separator()
        let start = i
        if byte == 43 || byte == 45 { i += 1 }
        let whole = i
        while digit { i += 1 }
        let integer = i > whole
        if byte == 46 {
            i += 1
            let part = i
            while digit { i += 1 }
            guard integer || i > part else { throw Invalid.path }
        } else if !integer { throw Invalid.path }
        if byte == 69 || byte == 101 {
            i += 1
            if byte == 43 || byte == 45 { i += 1 }
            guard digit else { throw Invalid.path }
            while digit { i += 1 }
        }
        guard i-start <= 32,let value = Double(String(decoding:bytes[start..<i],as:UTF8.self)),
              value.isFinite,abs(value) <= 100000 else { throw Invalid.path }
        return CGFloat(value)
    }
    mutating func flag() throws -> Bool {
        separator()
        guard byte == 48 || byte == 49 else { throw Invalid.path }
        let result = byte == 49
        i += 1
        return result
    }
    func checked(_ point:CGPoint) throws -> CGPoint {
        guard abs(point.x) <= 100000,abs(point.y) <= 100000 else { throw Invalid.path }
        return point
    }
    mutating func point(_ base:CGPoint) throws -> CGPoint {
        let x = try number(),y = try number()
        return try checked(CGPoint(x:base.x+x,y:base.y+y))
    }
    func reflected(_ control:CGPoint?,at current:CGPoint) throws -> CGPoint {
        guard let control else { return current }
        return try checked(CGPoint(x:2*current.x-control.x,y:2*current.y-control.y))
    }
    mutating func build() throws -> CGPath {
        var command:UInt8 = 0
        var p = CGPoint.zero,origin = CGPoint.zero
        var lastCubic:CGPoint?,lastQuad:CGPoint?
        var started = false
        while true {
            spaces()
            if i == bytes.count { break }
            guard remaining > 0,!Task.isCancelled else { throw Invalid.path }
            remaining -= 1
            if (65...90).contains(byte) || (97...122).contains(byte) {
                command = byte
                i += 1
                spaces()
                guard byte != 44 else { throw Invalid.path }
            }
            let relative = command >= 97
            let base = relative ? p : CGPoint.zero
            let name = relative ? command - 32 : command
            guard started || name == 77 else { throw Invalid.path }
            let c = lastCubic,q = lastQuad
            lastCubic = nil
            lastQuad = nil
            switch name {
            case 77: // M, subsequent pairs are implicit L/l
                p = try point(base)
                origin = p
                path.move(to:p)
                started = true
                command = relative ? 108 : 76
            case 76: // L
                p = try point(base)
                path.addLine(to:p)
            case 72,86: // H V
                let value = try number()
                if name == 72 { p.x = base.x+value } else { p.y = base.y+value }
                path.addLine(to:try checked(p))
            case 67,83: // C S
                let a:CGPoint
                if name == 67 { a = try point(base) } else { a = try reflected(c,at:p) }
                let b = try point(base)
                p = try point(base)
                path.addCurve(to:p,control1:a,control2:b)
                lastCubic = b
            case 81,84: // Q T
                let control:CGPoint
                if name == 81 { control = try point(base) } else { control = try reflected(q,at:p) }
                p = try point(base)
                path.addQuadCurve(to:p,control:control)
                lastQuad = control
            case 65: // A, only the destination can be relative
                let rx = try number(),ry = try number(),angle = try number()
                let large = try flag(),sweep = try flag()
                let end = try point(base)
                try arc(from:p,to:end,rx:abs(Double(rx)),ry:abs(Double(ry)),
                        rotation:Double(angle),large:large,sweep:sweep)
                p = end
            case 90: // Z
                path.closeSubpath()
                p = origin
                command = 0
            default:throw Invalid.path
            }
        }
        guard started,!path.isEmpty else { throw Invalid.path }
        let box = path.boundingBox
        guard [box.minX,box.minY,box.maxX,box.maxY].allSatisfy({ $0.isFinite && abs($0) <= 100000 }) else {
            throw Invalid.path
        }
        guard let frozen = path.copy() else { throw Invalid.path }
        return frozen
    }
    // SVG endpoint-to-center conversion. Split ellipses into at most eight
    // cubic segments, charging every generated curve against the path limit.
    mutating func arc(from start:CGPoint,to end:CGPoint,rx:Double,ry:Double,
                      rotation:Double,large:Bool,sweep:Bool) throws {
        guard start != end else { return }
        guard rx > 0,ry > 0 else { path.addLine(to:end);return }
        let phi = rotation.truncatingRemainder(dividingBy:360) * .pi/180
        let cs = cos(phi),sn = sin(phi)
        let dx = Double(start.x-end.x)/2,dy = Double(start.y-end.y)/2
        let x = cs*dx+sn*dy,y = cs*dy-sn*dx
        let length = hypot(x/rx,y/ry)
        guard length > 0,length.isFinite else { throw Invalid.path }
        let a = rx*max(1,length),b = ry*max(1,length)
        guard a > 0,b > 0,a <= 200000,b <= 200000 else { throw Invalid.path }
        let u = x/a,v = y/b
        let norm = min(1,length)
        let k = sqrt(max(0,1-norm*norm)) * (large == sweep ? -1.0 : 1.0)
        let cx = (v/norm)*k,cy = -(u/norm)*k
        let centerX = (Double(start.x)+Double(end.x))/2 + cs*a*cx - sn*b*cy
        let centerY = (Double(start.y)+Double(end.y))/2 + sn*a*cx + cs*b*cy
        let begin = atan2(v-cy,u-cx)
        var delta = atan2(-v-cy,-u-cx)-begin
        if sweep && delta < 0 { delta += 2 * .pi }
        if !sweep && delta > 0 { delta -= 2 * .pi }
        guard delta.isFinite else { throw Invalid.path }
        let steps = max(1,Int(ceil(abs(delta) / (.pi/4))))
        guard steps <= 8,steps-1 <= remaining else { throw Invalid.path }
        remaining -= steps-1
        let step = delta/Double(steps)
        let t = tan(step/2)
        let alpha = sin(step)*(sqrt(4+3*t*t)-1)/3
        func sample(_ angle:Double,_ tangent:Double) -> CGPoint {
            let x = a*(cos(angle)-tangent*sin(angle))
            let y = b*(sin(angle)+tangent*cos(angle))
            return CGPoint(x:centerX+cs*x-sn*y,y:centerY+sn*x+cs*y)
        }
        for j in 0..<steps {
            let first = begin+Double(j)*step,second = first+step
            let p = try checked(j+1 == steps ? end : sample(second,0))
            let c1 = try checked(sample(first,alpha))
            let c2 = try checked(sample(second,-alpha))
            path.addCurve(to:p,control1:c1,control2:c2)
        }
    }
}

// BasTarget.Video and BasTarget.Bangumi. The button label is never a URL,
// identifier or prompt. Resolve only typed site identifiers after consent.
struct BasNavigation:Equatable,Sendable {
    enum Destination:Equatable,Sendable {
        case video(Int,Int)
        case bvid(String,Int)
        case bangumi(Int?,Int?)
    }
    let destination:Destination
    let milliseconds:Int
    init?(_ kind:String,fields:[String:Int],milliseconds:Int,bvid:String? = nil) {
        guard (0...86_400_000).contains(milliseconds),
              fields.values.allSatisfy({ $0 > 0 && $0 < (1 << 51) }) else { return nil }
        self.milliseconds = milliseconds
        switch kind {
        case "av":
            guard fields.keys.allSatisfy({ $0 == "av" || $0 == "page" }) else { return nil }
            let page = fields["page"] ?? 1
            guard page <= Int(Int32.max) else { return nil }
            if let bvid {
                guard CardVideoID.isCanonicalBV(bvid) else { return nil }
                if let aid = fields["av"],CardVideoID("av\(aid)")?.bvid != bvid { return nil }
                destination = .bvid(bvid,page)
            } else if let aid = fields["av"] {
                destination = .video(aid,page)
            } else { return nil }
        case "bangumi":
            guard bvid == nil,!fields.isEmpty,fields.keys.allSatisfy({ $0 == "seasonId" || $0 == "episodeId" }) else { return nil }
            destination = .bangumi(fields["seasonId"],fields["episodeId"])
        default: return nil
        }
    }

    // Detail accepts whole seconds. Explicit zero must not resume old history.
    var seconds:Int { milliseconds / 1000 }
    var prompt:String {
        let label:String
        switch destination {
        case .video(let id,let page): label = "稿件 av\(id) 第 \(page) P"
        case .bvid(let id,let page): label = "稿件 \(id) 第 \(page) P"
        case .bangumi(let season,let episode):
            label = "番剧" + (season.map { " ss\($0)" } ?? "") + (episode.map { " ep\($0)" } ?? " 首集")
        }
        return "\(label)，定位到 \(webSeconds) 秒。应用内按整秒打开，网页版保留毫秒。选择网页版会暂停当前播放。"
    }
    // BasDanmakuOverlay.activate and seconds(). Build the official site
    // path only from validated typed fields. Never interpret a label as a URL.
    var webSeconds:String {
        var tail = String(1000 + milliseconds % 1000).dropFirst()
        while tail.last == "0" { tail = tail.dropLast() }
        return tail.isEmpty ? String(seconds) : "\(seconds).\(tail)"
    }
    var webAddress:URL? {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "www.bilibili.com"
        var fields:[URLQueryItem] = []
        switch destination {
        case .video(let aid,let page):
            address.path = "/video/av\(aid)"
            fields.append(.init(name:"p",value:String(page)))
        case .bvid(let code,let page):
            address.path = "/video/" + code
            fields.append(.init(name:"p",value:String(page)))
        case .bangumi(let season,let episode):
            if let episode { address.path = "/bangumi/play/ep\(episode)" }
            else if let season { address.path = "/bangumi/play/ss\(season)" }
            else { return nil }
        }
        fields.append(URLQueryItem(name:"t",value:webSeconds))
        address.queryItems = fields
        return address.url
    }
    struct WebVisit:Identifiable,Equatable,Sendable {
        let id:UUID
        let url:URL
        let origin:Origin
        func accepts(scope:HistoryScope,media:String?,locked:Bool) -> Bool {
            !locked && scope == origin.scope && media == origin.media
        }
    }
    private func playable(_ item:Media) -> Bool {
        item.kind == .video && item.cid > 0 && item.episodeRestriction == nil &&
            (milliseconds == 0 || seconds < item.duration)
    }
    var videoCode:String? {
        switch destination {
        case .video(let aid,_): return CardVideoID("av\(aid)")?.bvid
        case .bvid(let code,_): return code
        case .bangumi: return nil
        }
    }
    func video(_ detail:VideoMetadata) -> Media? {
        guard let videoCode,detail.media.bv == videoCode,detail.media.episode == 0,
              detail.media.aid > 0,CardVideoID("av\(detail.media.aid)")?.bvid == videoCode else { return nil }
        let page:Int
        switch destination {
        case .video(let aid,let number):
            guard detail.media.aid == aid else { return nil }
            page = number
        case .bvid(_,let number): page = number
        case .bangumi: return nil
        }
        var media = detail.media
        if detail.parts.isEmpty {
            guard page == 1 else { return nil }
        } else {
            let selected = detail.parts.filter { $0.number == page }
            guard selected.count == 1,let part = selected.first else { return nil }
            media.cid = part.id
            media.duration = part.duration
        }
        return playable(media) ? media : nil
    }
    func bangumi(_ data:Wire) -> Media? {
        guard case .bangumi(let season,let episode) = destination,
              let id = data["season_id"].actionCount.intValue,id > 0,id < (1 << 51),
              season == nil || season == id,let parent = Media(data,kind:.season) else { return nil }
        let catalog = SeasonCatalog(parent:parent,detail:data)
        let selected:Media?
        if let episode {
            let matches = catalog.sections.flatMap(\.items).filter { $0.episode == episode }
            guard matches.count == 1 else { return nil }
            selected = matches.first
        } else {
            // Never fall through to a trailer, the account's last episode or
            // the next playable episode if the requested main one is blocked.
            selected = catalog.sections.first(where:{ $0.id == 0 })?.items.first
        }
        guard let selected,selected.episode > 0,selected.season == id,playable(selected) else { return nil }
        return selected
    }
    struct Origin:Equatable,Sendable {
        let media:String
        let scope:HistoryScope
        let revision:UUID
        let seek:UInt
    }
    struct Request:Identifiable,Equatable,Sendable {
        let id = UUID()
        let target:BasNavigation
        let origin:Origin
    }
    struct Gate {
        private(set) var pending:Request?
        private(set) var approved:Request?
        mutating func offer(_ link:BasNavigation,from origin:Origin) {
            approved = nil
            pending = Request(target:link,origin:origin)
        }
        mutating func browser(_ request:Request,current:Origin?) -> WebVisit? {
            guard request == pending else { return nil }
            pending = nil
            guard request.origin == current,let address = request.target.webAddress else { return nil }
            return WebVisit(id:request.id,url:address,origin:request.origin)
        }
        mutating func accept(_ request:Request,current:Origin?) {
            guard request == pending else { return }
            pending = nil
            if current == request.origin { approved = request }
        }
        mutating func consume(_ request:Request,current:Origin?) -> Bool {
            guard approved == request else { return false }
            approved = nil
            return request.origin == current
        }
    }
}

// BiliPai 711 · BasModels / BasLexer / BasScriptParser / BasTimeline.
// Accept retained text, paths and buttons with typed targets. Unknown commands
// and unsupported targets fail the whole row. Templates bind typed data.
struct BasScene:Sendable,Equatable {
    struct Budget {
        private var rows = 256
        private var bytes = 262144
        mutating func admit(_ length:Int) -> Bool {
            guard rows > 0,length > 0,length <= 16384,length <= bytes else { return false }
            rows -= 1
            bytes -= length
            return true
        }
    }
    struct Value:Sendable {
        let number:Double
        var percent = false
        var text:String?
        var ease:Ease?
        var link:BasNavigation?
        func resolve(_ span:Double) -> Double { percent ? number * span / 100 : number }
    }
    enum Ease:Sendable {
        case linear,curve(Double,Double,Double,Double),steps(Int,String)
        static func parse(_ input:String) -> Self? {
            let name = input.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            switch name {
            case "linear":return .linear
            case "ease":return .curve(0.25,0.1,0.25,1)
            case "ease-in":return .curve(0.42,0,1,1)
            case "ease-out":return .curve(0,0,0.58,1)
            case "ease-in-out":return .curve(0.42,0,0.58,1)
            case "step-start":return .steps(1,"start")
            case "step-end":return .steps(1,"end")
            default:break
            }
            guard let opening = name.firstIndex(of:"("),name.last == ")" else { return nil }
            let function = String(name[..<opening]).trimmingCharacters(in:.whitespaces)
            let args = String(name[name.index(after:opening)...].dropLast()).components(separatedBy:",")
                .map { $0.trimmingCharacters(in:.whitespaces) }
            if function == "steps",args.count == 1 || args.count == 2,
               let count = Int(args[0]),(1...10000).contains(count) {
                let kind = args.count == 2 ? args[1] : "end"
                guard ["start","end","jump-start","jump-end","jump-none","jump-both"].contains(kind),
                      kind != "jump-none" || count > 1 else { return nil }
                return .steps(count,kind)
            }
            let numbers = args.compactMap { Double($0) }
            guard function == "cubic-bezier",args.count == 4,numbers.count == 4,
                  numbers.allSatisfy({ $0.isFinite && abs($0) <= 10 }),
                  (0...1).contains(numbers[0]),(0...1).contains(numbers[2]) else { return nil }
            return .curve(numbers[0],numbers[1],numbers[2],numbers[3])
        }
        func map(_ t:Double) -> Double {
            switch self {
            case .linear:return t
            case .steps(let count,let kind):
                let extra = ["start","jump-start","jump-both"].contains(kind) ? 1.0 : 0.0
                let jumps = count + (kind == "jump-none" ? -1 : (kind == "jump-both" ? 1 : 0))
                return min(1,(floor(t * Double(count)) + extra) / Double(jumps))
            case let .curve(x1,y1,x2,y2):
                guard t > 0,t < 1 else { return t }
                func curve(_ p:Double,_ a:Double,_ b:Double) -> Double {
                    let q = 1-p
                    return 3*q*q*p*a + 3*q*p*p*b + p*p*p
                }
                var low = 0.0,high = 1.0
                for _ in 0..<36 {
                    let mid = (low+high)/2
                    if curve(mid,x1,x2) < t { low = mid } else { high = mid }
                }
                return curve((low+high)/2,y1,y2)
            }
        }
    }
    // BasScenePainter.Node retains an immutable path across resizes, seeks
    // and animation frames. Parser.paths also shares equal d strings.
    struct Vector:@unchecked Sendable {
        let path:CGPath
        let box:CGRect?
        let bounds:CGRect
        let segments:Int
        init(path:CGPath,box:CGRect?) {
            self.path = path
            self.box = box
            self.bounds = path.boundingBox
            var count = 0
            path.applyWithBlock { _ in count += 1 }
            self.segments = count
        }
        static func makePath(_ source:String) -> CGPath? {
            guard !source.isEmpty,source.utf8.count <= 8192,!Task.isCancelled else { return nil }
            var reader = BasPathData(bytes:Array(source.utf8))
            return try? reader.build()
        }
        struct Layout {
            let size:CGSize
            let offset:CGPoint
            let factor:CGFloat
            let clip:Bool
        }
        func layout(width:CGFloat?,height:CGFloat?) -> Layout? {
            guard segments > 0 else { return nil }
            guard let box else {
                // No viewBox means natural authored coordinates, even for
                // negative bounds and open horizontal/vertical strokes.
                let w = max(0,bounds.maxX,bounds.width)
                let h = max(0,bounds.maxY,bounds.height)
                return Layout(size:CGSize(width:w,height:h),offset:.zero,factor:1,clip:false)
            }
            guard box.width > 0,box.height > 0 else { return nil }
            var w = width ?? box.width,h = height ?? box.height
            if width != nil && height == nil { h = w * box.height/box.width }
            if height != nil && width == nil { w = h * box.width/box.height }
            let factor = min(w/box.width,h/box.height)
            guard w > 0,h > 0,w <= 16384,h <= 16384,factor > 0,factor < 4096 else { return nil }
            let dx = (w-box.width*factor)/2-box.minX*factor
            let dy = (h-box.height*factor)/2-box.minY*factor
            let projected = [dx,dy,dx+bounds.minX*factor,dx+bounds.maxX*factor,
                             dy+bounds.minY*factor,dy+bounds.maxY*factor]
            guard projected.allSatisfy({ $0.isFinite && abs($0) <= 1e7 }) else { return nil }
            return Layout(size:CGSize(width:w,height:h),offset:CGPoint(x:dx,y:dy),factor:factor,clip:true)
        }
        // Bound both passes without walking the CGPath on the drawing thread.
        func cost(fill:Bool,stroke:Bool) -> Int {
            let passes = (fill ? 1 : 0) + (stroke ? 1 : 0)
            return (max(1,segments)*passes + 63)/64
        }
    }
    struct VectorPaint {
        let fill,border:Int
        let fillAlpha,borderAlpha:Double
        let width:CGFloat
        init(_ node:Element,tint:Int?,opacity:Double) {
            fill = tint ?? Int(node.number("fillColor",16777215))
            border = Int(node.number("borderColor"))
            fillAlpha = min(1,max(0,opacity * node.number("fillAlpha",1)))
            borderAlpha = min(1,max(0,opacity * node.number("borderAlpha",1)))
            width = CGFloat(min(64,max(0,node.number("borderWidth"))))
        }
        var drawsBorder:Bool { width > 0 && borderAlpha > 0 }
    }
    // BasScenePainter measures each hard line, including trailing blank
    // lines. Store only invariant style here; the fill may animate every frame.
    struct Caption:Sendable {
        let lines:[String]
        let outline:Int
        let stroke:CGFloat
        let shadow:Bool
        init(_ node:Element,text:String) {
            lines = text.split(omittingEmptySubsequences:false,whereSeparator:{ $0.isNewline }).map(String.init)
            outline = Int(node.number("strokeColor",16777215)) & 0xffffff
            // BasScenePainter clears the label shadow before painting buttons.
            stroke = node.button ? 0 : CGFloat(min(12,max(0,node.number("strokeWidth"))))
            shadow = !node.button && node.number("textShadow",1) != 0
        }
        var margin:CGFloat { max(1+stroke/2,shadow ? 5 : 1) }
    }
    struct Event:Sendable {
        let key:String
        let value:Value
        let first,end,order:Int
        let ease:Ease
        func masks(_ earlier:Self) -> Bool {
            guard order > earlier.order else { return false }
            let transform = ["x","y","rotateX","rotateY","rotateZ","scale"]
            guard key == earlier.key || (transform.contains(key) && transform.contains(earlier.key)) else { return false }
            if first == end && earlier.first == earlier.end { return first == earlier.first }
            if first == end { return first >= earlier.first && first < earlier.end }
            if earlier.first == earlier.end { return earlier.first >= first && earlier.first < end }
            return first < earlier.end && earlier.first < end
        }
    }
    // BasTimeline.NumericTrack / TextTrack. Conflict removal guarantees that
    // consecutive events on one property cannot overlap. Its previous target
    // is therefore the exact starting coefficient, even at touching endpoints.
    // Keep original units so a resize/seek never reuses a sampled pixel value.
    struct Track:Sendable {
        let events:[Event]
        func active(at ms:Int) -> (Event,Value?)? {
            var low = 0,high = events.count
            while low < high {
                let mid = low + (high-low)/2
                if events[mid].first <= ms { low = mid+1 } else { high = mid }
            }
            guard low > 0 else { return nil }
            return (events[low-1],low > 1 ? events[low-2].value : nil)
        }
    }
    // BasValue. Keep the spelling of positive decimal IDs distinct from
    // signed, fractional, hexadecimal and percentage values through binding.
    enum Argument:Sendable,Equatable {
        case number(Double,Bool),integer(Int),time(Int),string(String),reference(String)
        case object(String,[String:Argument]),array([Argument])
    }
    struct Element:Sendable {
        let name:String
        var attributes:[String:Value]
        // Extra typed data is inert. It cannot create a render channel, a
        // navigation target, a filter caption or an animation lifetime.
        var metadata:[String:Argument] = [:]
        var vector:Vector?
        var duration = 4000
        var events:[Event] = []
        var tracks:[Track] = []
        var children:[Int] = []
        func number(_ key:String,_ fallback:Double = 0) -> Double { attributes[key]?.number ?? fallback }
        var button = false
        var typeFamily:DanmakuTypeface.Family = .sans
        func typeLevel(_ preference:Int) -> Int {
            DanmakuTypeface.level(preference,bold:number("bold",button ? 0 : 1) != 0)
        }
        var content:String { attributes[button ? "text" : "content"]?.text ?? "请输入内容" }
        var destinationMS:Int? {
            guard button,let time = attributes["target"],time.link == nil else { return nil }
            return Int(exactly:time.number)
        }
        // A plugin tint replaces the label, never the fixed button background.
        var coloredBorder:Bool {
            if button { return number("fillAlpha",1) > 0 && number("fillColor",16777215) != 16777215 }
            return vector != nil && number("borderWidth") > 0 && number("borderAlpha",1) > 0 && number("borderColor") != 16777215
        }
        var colorful:Bool {
            if button { return coloredBorder || (number("textAlpha",1) > 0 && number("textColor") != 16777215) }
            if vector != nil {
                return coloredBorder || (number("fillAlpha",1) > 0 && number("fillColor",16777215) != 16777215)
            }
            return number("color",16777215) != 16777215
        }
        // BasScenePainter adds 20 and 10 on each side. Only text can
        // have a parent, so a button is a root with translation and uniform scale.
        struct ButtonLayout {
            let origin:CGPoint
            let size:CGSize
            let rect:CGRect
            let visible:CGRect
            let label:CGRect
            let destination:Int?
            let link:BasNavigation?
        }
        func buttonLayout(_ frame:Frame,glyphs:CGSize,stage:CGRect,tint:Int? = nil) -> ButtonLayout? {
            guard button,frame.scale.isFinite,abs(frame.scale) > 0.0001,abs(frame.scale) <= 16,
                  frame.x.isFinite,frame.y.isFinite,glyphs.width.isFinite,glyphs.height.isFinite,
                  glyphs.width >= 0,glyphs.height >= 0,glyphs.width <= 4096,glyphs.height <= 2048,
                  stage.width > 0,stage.height > 0,stage.midX.isFinite,stage.midY.isFinite else { return nil }
            let s = CGFloat(frame.scale)
            // Match BasScenePainter's T * S. A negative uniform scale draws
            // left and above the authored origin. Only the hit rect is standardized.
            let origin = CGPoint(x:stage.minX+CGFloat(frame.x),y:stage.minY+CGFloat(frame.y))
            let size = CGSize(width:glyphs.width+40,height:glyphs.height+20)
            let rect = CGRect(origin:origin,size:CGSize(width:size.width*s,height:size.height*s)).standardized
            guard rect.width <= 8192,rect.height <= 4096 else { return nil }
            let label = rect.insetBy(dx:20*abs(s),dy:10*abs(s))
            let visible = stage.intersection(rect)
            // No invisible target and no large padding-only hit region after clipping.
            let ink = (tint ?? Int(number("textColor"))) & 0xffffff
            let sameFill = number("fillAlpha",1) >= 1 && ink == Int(number("fillColor",16777215))
            let readable = !sameFill && !frame.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                number("textAlpha",1) >= 1.0/255 && !label.intersection(stage).isEmpty && !visible.isEmpty
            let navigable = readable && attributes["text"]?.text != nil && number("textAlpha",1) >= 0.5 &&
                label.intersection(stage).width >= 8 && label.intersection(stage).height >= 8
            return ButtonLayout(origin:origin,size:size,rect:rect,visible:visible,label:label,destination:readable ? destinationMS : nil,
                                link:navigable ? attributes["target"]?.link : nil)
        }
        struct Frame {
            var x,y,scale,alpha,rotateX,rotateY,degrees,font:Double
            var color:Int
            var text:String
        }
        // Tracks are replayable in either direction. Simultaneous transform
        // conflicts were removed once, before this scene entered the window.
        func frame(_ ms:Int,width:Double,height:Double,stage:Double) -> Frame? {
            guard ms >= 0,ms < duration else { return nil }
            var pose = Frame(x:attributes["x"]?.resolve(width) ?? 0,y:attributes["y"]?.resolve(height) ?? 0,
                scale:number("scale",1),alpha:number("alpha",1),
                rotateX:number("rotateX"),rotateY:number("rotateY"),degrees:number("rotateZ"),
                font:attributes["fontSize"]?.resolve(stage) ?? 25,color:Int(number("color",16777215)),text:content)
            for track in tracks {
                guard let (event,previous) = track.active(at:ms) else { continue }
                let destination = event.value
                if event.key == "content" || event.key == "text" { pose.text = destination.text ?? content;continue }
                if event.key == "fontSize" { pose.font = destination.resolve(stage);continue }
                let p = ms >= event.end ? 1.0 : event.ease.map(Double(ms-event.first)/Double(event.end-event.first))
                func blend(_ initial:Double,_ span:Double = 100) -> Double {
                    let start = previous?.resolve(span) ?? initial
                    return start + (destination.resolve(span)-start)*p
                }
                switch event.key {
                case "x":pose.x = blend(pose.x,width)
                case "y":pose.y = blend(pose.y,height)
                case "alpha":pose.alpha = blend(pose.alpha)
                case "scale":pose.scale = blend(pose.scale)
                case "rotateX":pose.rotateX = blend(pose.rotateX)
                case "rotateY":pose.rotateY = blend(pose.rotateY)
                case "rotateZ":pose.degrees = blend(pose.degrees)
                case "color":
                    var rgb = 0
                    let from = previous.map { Int($0.number) } ?? pose.color
                    for shift in [16,8,0] {
                        let a = (from >> shift) & 255
                        let b = (Int(destination.number) >> shift) & 255
                        let channel = Int((Double(a)+Double(b-a)*p).rounded())
                        rgb |= min(255,max(0,channel)) << shift
                    }
                    pose.color = rgb
                default:break
                }
            }
            return pose
        }
    }
    // BasScenePainter.transform. Keep three spatial axes until the actual
    // draw call. A child displaced along a tilted parent also moves in depth.
    struct World {
        typealias Axis = SIMD3<Double>
        var x = Axis(1,0,0)
        var y = Axis(0,1,0)
        var z = Axis(0,0,1)
        var origin = Axis(repeating:0)

        private static func turn(_ a:Axis,_ b:Axis,_ degrees:Double) -> (Axis,Axis) {
            let angle = degrees.truncatingRemainder(dividingBy:360)
            if angle == 0 { return (a,b) }
            let radians = angle * Double.pi / 180
            let c = cos(radians),s = sin(radians)
            return (a*c + b*s,b*c - a*s)
        }
        func placing(_ frame:Element.Frame,box:CGSize,anchorX:Double,anchorY:Double) -> World {
            // Postmultiply T, Rx, Ry, Rz, uniform scale and the anchor offset.
            var a = x,b = y,c = z
            (b,c) = Self.turn(b,c,frame.rotateX)
            (c,a) = Self.turn(c,a,frame.rotateY)
            (a,b) = Self.turn(a,b,frame.degrees)
            a *= frame.scale
            b *= frame.scale
            c *= frame.scale
            var p = origin + x*frame.x + y*frame.y
            p -= a * (Double(box.width)*anchorX)
            p -= b * (Double(box.height)*anchorY)
            return World(x:a,y:b,z:c,origin:p)
        }
        struct Screen {
            let u,v,t:Axis
            let cost:Int
            func point(_ x:Double,_ y:Double) -> CGPoint? {
                let p = t + u*x + v*y
                guard p.z.isFinite,p.z >= 1.0/32 else { return nil }
                let a = p.x/p.z,b = p.y/p.z
                guard abs(a) <= 1e6,abs(b) <= 1e6 else { return nil }
                return CGPoint(x:a,y:b)
            }
            var affine:CGAffineTransform? {
                guard u.z == 0,v.z == 0,t.z >= 1.0/32 else { return nil }
                return CGAffineTransform(a:u.x/t.z,b:u.y/t.z,c:v.x/t.z,d:v.y/t.z,tx:t.x/t.z,ty:t.y/t.z)
            }
        }
        func screen(stage:CGRect,ink:CGRect,displayScale:Double = 1) -> Screen? {
            guard stage.width > 0,stage.height > 0,stage.width.isFinite,stage.height.isFinite,
                  stage.midX.isFinite,stage.midY.isFinite,!ink.isNull,!ink.isInfinite,
                  ink.width <= 16400,ink.height <= 8208 else { return nil }
            let distance = max(1,Double(stage.width)/(2*tan(27.5 * Double.pi / 180)))
            func column(_ p:Axis,_ w:Double) -> Axis {
                let depth = p.z/distance
                return Axis(p.x + w*Double(stage.minX) - Double(stage.midX)*depth,
                            p.y + w*Double(stage.minY) - Double(stage.midY)*depth,w-depth)
            }
            let u = column(x,0),v = column(y,0),t = column(origin,1)
            // Reject singular planes and bound the raster cost of a grouped filter.
            let det = u.x*(v.y*t.z-v.z*t.y) - u.y*(v.x*t.z-v.z*t.x) + u.z*(v.x*t.y-v.y*t.x)
            guard det.isFinite,abs(det) > 1e-12 else { return nil }
            let tilted = u.z != 0 || v.z != 0
            // A projected layer is rasterized in physical pixels. Bound both
            // its longest side and total storage before allocating the filter.
            guard displayScale.isFinite,displayScale > 0 else { return nil }
            let pixels = max(1,displayScale)
            let side = Double(max(ink.width,ink.height))*pixels
            let area = Double(ink.width*ink.height)*pixels*pixels
            guard area.isFinite,!tilted || (side <= 8192 && area <= 4194304) else { return nil }
            let cost = tilted ? 4 + Int(area/524288) : 1
            let screen = Screen(u:u,v:v,t:t,cost:cost)
            // The denominator is linear on the plane. Checking its extrema
            // at the corners also covers stroke and shadow beyond the glyphs.
            for a in [ink.minX,ink.maxX] {
                for b in [ink.minY,ink.maxY] {
                    guard screen.point(Double(a),Double(b)) != nil else { return nil }
                }
            }
            return screen
        }
    }
    // Distinguish equal targets in different parsed rows without retaining scripts in a hit map.
    let hitIdentity = UUID()
    // The plugin pipeline tests the BAS program before evaluating its text.
    let source:String
    let elements:[Element]
    let roots:[Int]
    let duration:Int
    let content:String
    let colorful:Bool
    private let coloredBorder:Bool
    // BasDanmakuFilterPolicy. The plugin replaces text and path fills only.
    func isColorful(base:Int,tint:Int?) -> Bool {
        if let tint { return (tint & 0xffffff) != 0xffffff || coloredBorder }
        return (base & 0xffffff) != 0xffffff || colorful
    }
    static func == (lhs:Self,rhs:Self) -> Bool { lhs.source == rhs.source }
    func window(_ start:Double) -> (Double,Double) {
        (start,(start+Double(duration)/1000).nextDown)
    }
    static func parse(_ source:String) -> Self? {
        guard !source.isEmpty,source.utf8.count <= 16384,!Task.isCancelled else { return nil }
        return try? Parser(source).compile(source)
    }
    private enum Invalid:Error { case script }
    private enum Token:Equatable {
        case word(String),string(String),number(Double),hex(Double),time(Int),symbol(UInt8),identifier(Int),end
    }
    private final class Lexer {
        let data:[UInt8]
        var i = 0
        init(_ source:String) { data = Array(source.utf8) }
        var current:UInt8 { i < data.count ? data[i] : 0 }
        func take(_ byte:UInt8) -> Bool {
            guard current == byte else { return false }
            i += 1
            return true
        }
        static func letter(_ byte:UInt8) -> Bool {
            (65...90).contains(byte) || (97...122).contains(byte) || [95,36,64].contains(byte)
        }
        var digit:Bool { (48...57).contains(current) }
        func decimal() throws -> Double {
            let first = i
            while digit { i += 1 }
            if take(46) {
                guard digit else { throw Invalid.script }
                while digit { i += 1 }
            }
            if take(101) || take(69) {
                if current == 43 || current == 45 { i += 1 }
                guard digit else { throw Invalid.script }
                while digit { i += 1 }
            }
            guard first < i,i-first <= 32,let n = Double(String(decoding:data[first..<i],as:UTF8.self)),
                  n.isFinite,n < Double(1 << 51) else { throw Invalid.script }
            return n
        }
        func numeric() throws -> Token {
            if current == 48,i+1 < data.count,data[i+1] == 120 || data[i+1] == 88 {
                i += 2
                let first = i
                while digit || (65...70).contains(current) || (97...102).contains(current) { i += 1 }
                guard i-first <= 8,let value = UInt32(String(decoding:data[first..<i],as:UTF8.self),radix:16),
                      value <= 0xffffff else { throw Invalid.script }
                return .hex(Double(value))
            }
            let first = i
            var n = try decimal()
            var last = -1,total = 0.0
            while current == 104 || current == 109 || current == 115 {
                let rank:Int
                if take(104) { rank = 0 }
                else if take(109) { rank = take(115) ? 3 : 1 }
                else { i += 1;rank = 2 }
                guard rank > last else { throw Invalid.script }
                last = rank
                total += n * [3600000.0,60000,1000,1][rank]
                if !digit && current != 46 { break }
                n = try decimal()
                guard [104,109,115].contains(current) else { throw Invalid.script }
            }
            guard total <= 86_400_000 else { throw Invalid.script }
            if last >= 0 { return .time(Int(total)) }
            // A template parameter can be used as an ID long after lexing.
            // Never infer that from a rounded floating point value.
            if data[first] != 48,i-first <= 16,[0,9,10,12,13,32,41,44,47,59,93,125].contains(current),
               let id = Int(String(decoding:data[first..<i],as:UTF8.self)),id > 0,id < (1 << 51) {
                return .identifier(id)
            }
            guard n <= 16777215 else { throw Invalid.script }
            return .number(n)
        }
        func string() throws -> String {
            var encoded:[UInt8] = [34]
            while i < data.count {
                let c = current
                i += 1
                if c == 34 {
                    encoded.append(c)
                    guard let value = try? JSONDecoder().decode(String.self,from:Data(encoded)),
                          !value.utf8.contains(0) else { throw Invalid.script }
                    return value
                }
                guard c >= 32 else { throw Invalid.script }
                if c == 92 {
                    if take(39) { encoded.append(39);continue }
                    if take(120) { encoded += [92,117,48,48];continue }
                    guard [110,114,116,92,34,117].contains(current) else { throw Invalid.script }
                    encoded.append(92)
                    encoded.append(current)
                    i += 1
                } else { encoded.append(c) }
            }
            throw Invalid.script
        }
        func next() throws -> Token {
            while i < data.count {
                if [9,10,12,13,32].contains(current) { i += 1;continue }
                if take(47) {
                    guard take(47) else { throw Invalid.script }
                    while i < data.count && current != 10 && current != 13 { i += 1 }
                    continue
                }
                if take(34) { return .string(try string()) }
                if Self.letter(current) {
                    let first = i
                    while Self.letter(current) || digit { i += 1 }
                    guard i-first <= 64 else { throw Invalid.script }
                    return .word(String(decoding:data[first..<i],as:UTF8.self))
                }
                if digit || current == 46 { return try numeric() }
                let c = current
                guard "=()[]{},;%+-".utf8.contains(c) else { throw Invalid.script }
                i += 1
                return .symbol(c)
            }
            return .end
        }
    }
    private final class Parser {
        let lexer:Lexer
        var token:Token = .end
        var elements:[Element] = []
        var paths:[String:CGPath] = [:]
        var indices:[String:Int] = [:]
        // Keep source order independently of a dictionary. Replacing an
        // object keeps its slot; turning it into a template removes that slot.
        struct Definition {
            let vector:Bool
            let button:Bool
            var fields:[String:Argument]
        }
        struct Template {
            let names:[String]
            let defaults:[String:Argument]
            let body:Definition
        }
        var names:[String] = []
        var objects:[String:Definition] = [:]
        var templates:[String:Template] = [:]
        var generated = 0
        var statements = 0
        var bindingBudget = 1024
        var expansionBudget = 4096
        var tracks:[String:[Event]] = [:]
        var ends:[String:Int] = [:]
        var order = 0
        var animated:[String] = []
        static let transforms:Set<String> = ["x","y","scale","alpha","rotateX","rotateY","rotateZ","content","fontSize","color"]
        static let base:Set<String> = ["x","y","scale","alpha","zIndex","duration","width","height"]
        static let labels:Set<String> = ["content","text","parent","d","viewBox","fontFamily"]
        init(_ source:String) { lexer = Lexer(source) }
        func advance() throws { token = try lexer.next() }
        func take(_ expected:Token) throws -> Bool {
            guard token == expected else { return false }
            try advance()
            return true
        }
        func expect(_ expected:Token) throws {
            guard try take(expected) else { throw Invalid.script }
        }
        func name() throws -> String {
            guard case let .word(value) = token,!["def","let","set","then","apply","clone"].contains(value)
            else { throw Invalid.script }
            try advance()
            return value
        }
        func ease() throws -> Ease {
            guard case let .string(value) = token,let result = Ease.parse(value) else { throw Invalid.script }
            try advance()
            return result
        }
        func duration() throws -> Int {
            guard case let .time(ms) = token else { throw Invalid.script }
            try advance()
            return ms
        }
        func aggregate(_ kind:String,depth:Int) throws -> Argument {
            guard depth < 8 else { throw Invalid.script }
            try expect(.symbol(123))
            let attrs = try fields(close:125,keys:nil,depth:depth+1,
                                   unique:kind == "seek" || kind == "av" || kind == "bangumi")
            return .object(kind,attrs.values)
        }
        func argument(references:Bool,depth:Int = 0) throws -> Argument {
            guard depth <= 8,!Task.isCancelled else { throw Invalid.script }
            switch token {
            case .string(let label):
                try advance()
                return .string(label)
            case .word:
                let kind = try name()
                if token == .symbol(123) { return try aggregate(kind,depth:depth) }
                guard references else { throw Invalid.script }
                return .reference(kind)
            case .symbol(91):
                try advance()
                var values:[Argument] = []
                if try take(.symbol(93)) { return .array(values) }
                repeat {
                    guard values.count < 32 else { throw Invalid.script }
                    let item = try argument(references:!values.isEmpty,depth:depth+1)
                    switch item {
                    case .array,.object: throw Invalid.script
                    default: values.append(item)
                    }
                } while try take(.symbol(44))
                try expect(.symbol(93))
                return .array(values)
            case .time: return .time(try duration())
            case .hex(let n):
                try advance()
                return .number(n,false)
            default:
                let negative = try take(.symbol(45))
                var positive = false
                if !negative { positive = try take(.symbol(43)) }
                switch token {
                case .identifier(let id):
                    try advance()
                    let percent = try take(.symbol(37))
                    if !negative,!positive,!percent { return .integer(id) }
                    guard id <= 16777215 else { throw Invalid.script }
                    return .number(negative ? -Double(id) : Double(id),percent)
                case .number(let n):
                    try advance()
                    return .number(negative ? -n : n,try take(.symbol(37)))
                default: throw Invalid.script
                }
            }
        }
        // Literal containers and references form one graph. Track ancestors
        // per branch, so siblings can share a parameter but cycles fail.
        func bind(_ value:Argument,parameters:[String:Argument],visiting:inout Set<String>,
                  depth:Int = 0) throws -> Argument {
            guard depth <= 8,expansionBudget > 0,!Task.isCancelled else { throw Invalid.script }
            expansionBudget -= 1
            switch value {
            case .reference(let key):
                guard bindingBudget > 0,let replacement = parameters[key],
                      visiting.insert(key).inserted else { throw Invalid.script }
                bindingBudget -= 1
                defer { visiting.remove(key) }
                return try bind(replacement,parameters:parameters,visiting:&visiting,depth:depth)
            case .object(let kind,let attrs):
                var resolved:[String:Argument] = [:]
                for (key,item) in attrs {
                    resolved[key] = try bind(item,parameters:parameters,visiting:&visiting,depth:depth+1)
                }
                return .object(kind,resolved)
            case .array(let values):
                var resolved:[Argument] = []
                for item in values {
                    resolved.append(try bind(item,parameters:parameters,visiting:&visiting,depth:depth+1))
                }
                return .array(resolved)
            default: return value
            }
        }
        func buttonTarget(_ input:Argument) throws -> Value {
            guard case let .object(kind,fields) = input else { throw Invalid.script }
            var ids:[String:Int] = [:],time = 0
            var bvid:String?
            for (key,item) in fields {
                switch key {
                case "time":
                    guard case let .time(ms) = item,(0...86_400_000).contains(ms) else { throw Invalid.script }
                    time = ms
                case "bvid":
                    guard kind == "av",case let .string(text) = item else { throw Invalid.script }
                    bvid = text
                case "av","page","seasonId","episodeId":
                    guard case let .integer(id) = item else { throw Invalid.script }
                    ids[key] = id
                default: throw Invalid.script
                }
            }
            if kind == "seek" {
                guard ids.isEmpty,bvid == nil else { throw Invalid.script }
                return Value(number:Double(time))
            }
            guard let link = BasNavigation(kind,fields:ids,milliseconds:time,bvid:bvid) else { throw Invalid.script }
            return Value(number:0,link:link)
        }
        // Validate after binding. A caption containing BAS syntax is always
        // one literal, and numeric, percent and duration units stay distinct.
        func checked(_ input:Argument,key:String) throws -> Value {
            if key == "target" { return try buttonTarget(input) }
            if key == "duration" {
                guard case let .time(ms) = input,(0...300_000).contains(ms) else { throw Invalid.script }
                return Value(number:Double(ms))
            }
            if Self.labels.contains(key) {
                let label:String
                switch input {
                case .string(let text),.reference(let text): label = text
                default: throw Invalid.script
                }
                guard label.utf8.count <= (key == "d" ? 8192 : 768),
                      (key != "content" && key != "text") || label.filter({ $0.isNewline }).count < 16 else { throw Invalid.script }
                return Value(number:0,text:label)
            }
            let n:Double,percent:Bool
            switch input {
            case .number(let value,let relative): n = value; percent = relative
            case .integer(let id) where id <= 16777215: n = Double(id); percent = false
            default: throw Invalid.script
            }
            if ["color","fillColor","borderColor","strokeColor","textColor"].contains(key) {
                guard !percent,n >= 0,n.rounded() == n else { throw Invalid.script }
            } else if abs(n) > 100000 { throw Invalid.script }
            return Value(number:n,percent:percent)
        }
        static func keys(vector:Bool,button:Bool) -> Set<String> {
            if button {
                return ["x","y","zIndex","scale","duration","text","fontSize","textColor",
                        "textAlpha","fillColor","fillAlpha","target"]
            }
            if vector { return base.union(["fillColor","fillAlpha","borderColor","borderAlpha","borderWidth","viewBox","d"]) }
            return base.union(transforms).union(["anchorX","anchorY","parent","fontFamily","bold","textShadow","strokeWidth","strokeColor"])
        }
        static let pathTransforms:Set<String> = ["x","y","alpha"]
        static func mutableKeys(vector:Bool,button:Bool) -> Set<String> {
            if button { return ["x","y","text","fontSize"] }
            return vector ? pathTransforms : transforms
        }
        static let visualKeys = keys(vector:false,button:false)
            .union(keys(vector:false,button:true)).union(keys(vector:true,button:false))
        func animation(vector:Bool,button:Bool) throws -> [String:Value] {
            try expect(.symbol(123))
            let mutable = Self.mutableKeys(vector:vector,button:button)
            var result:[String:Value] = [:]
            while try !take(.symbol(125)) {
                let key = try name()
                guard key != "target" else { throw Invalid.script }
                try expect(.symbol(61))
                let raw = try argument(references:true)
                if mutable.contains(key) {
                    if case let .array(values) = raw {
                        guard values.count == 2,case let .string(name) = values[1],
                              let easing = Ease.parse(name) else { throw Invalid.script }
                        var item = try checked(values[0],key:key)
                        item.ease = easing
                        result[key] = item
                    } else { result[key] = try checked(raw,key:key) }
                }
                _ = try take(.symbol(59))
            }
            return result
        }
        // Parameters use the same optional semicolon separators as definitions.
        // Only call sites use commas. Repeated parameter names retain their order.
        func fields(close:UInt8,keys:Set<String>?,depth:Int = 0,
                    unique:Bool = false) throws -> (order:[String],values:[String:Argument]) {
            var ordered:[String] = []
            var values:[String:Argument] = [:]
            while try !take(.symbol(close)) {
                let key = try name()
                if let keys,Self.visualKeys.contains(key),!keys.contains(key) { throw Invalid.script }
                if unique || (keys != nil && key == "target") {
                    guard values[key] == nil else { throw Invalid.script }
                }
                try expect(.symbol(61))
                if values[key] == nil {
                    guard ordered.count < 32 else { throw Invalid.script }
                    ordered.append(key)
                }
                values[key] = try argument(references:true,depth:depth)
                _ = try take(.symbol(59))
            }
            return (ordered,values)
        }
        func body(vector:Bool,button:Bool) throws -> Definition {
            try expect(.symbol(123))
            // BasScriptParser.validateProperties skips attributes outside the
            // element's schema. Keep text-only transforms from button templates
            // as metadata. materialize() uses the narrower render schema so
            // these never change the button's visibility, transform or hit map.
            var accepted = Self.keys(vector:vector,button:button)
            if button { accepted.formUnion(["alpha","rotateX","rotateY","rotateZ"]) }
            let attrs = try fields(close:125,keys:accepted)
            return Definition(vector:vector,button:button,fields:attrs.values)
        }
        func call(_ template:Template) throws -> Definition {
            var positional:[Argument] = []
            var named:[String:Argument] = [:]
            var count = 0
            while try !take(.symbol(41)) {
                count += 1
                guard count <= 64,!Task.isCancelled else { throw Invalid.script }
                if case .word = token {
                    let key = try name()
                    if try take(.symbol(61)) {
                        guard template.defaults[key] != nil else { throw Invalid.script }
                        named[key] = try argument(references:false)
                    } else {
                        // An identifier followed by a block is a positional
                        // aggregate, never a bare parameter at a call site.
                        positional.append(try aggregate(key,depth:0))
                    }
                } else {
                    positional.append(try argument(references:false))
                }
                if try !take(.symbol(44)) { try expect(.symbol(41)); break }
            }
            // Named values win even if a positional argument came first.
            var slot = 0
            for key in template.names where named[key] == nil {
                if slot < positional.count { named[key] = positional[slot]; slot += 1 }
                else { named[key] = template.defaults[key] }
            }
            guard slot == positional.count else { throw Invalid.script }
            var result = template.body
            for (key,original) in template.body.fields {
                var visiting = Set<String>()
                result.fields[key] = try bind(original,parameters:named,visiting:&visiting)
            }
            return result
        }
        func object(_ depth:Int) throws -> Definition {
            guard depth < 8,!Task.isCancelled else { throw Invalid.script }
            if try take(.symbol(40)) {
                var result = try object(depth+1)
                if token == .symbol(123) {
                    let extra = try body(vector:result.vector,button:result.button)
                    result.fields.merge(extra.fields) { _,fresh in fresh }
                }
                try expect(.symbol(41))
                return result
            }
            let base = try name()
            if try take(.symbol(40)) {
                guard let template = templates[base] else { throw Invalid.script }
                return try call(template)
            }
            if base == "text" || base == "path" || base == "button" {
                return try body(vector:base == "path",button:base == "button")
            }
            guard var value = objects[base] else { throw Invalid.script }
            let extra = try body(vector:value.vector,button:value.button)
            value.fields.merge(extra.fields) { _,fresh in fresh }
            return value
        }
        func freshName() -> String {
            while true {
                let key = "@bas_\(generated)"
                generated += 1
                if objects[key] == nil,templates[key] == nil { return key }
            }
        }
        func store(_ value:Definition,as id:String) throws {
            if objects[id] == nil {
                guard names.count < 24 else { throw Invalid.script }
                names.append(id)
            }
            templates[id] = nil
            objects[id] = value
        }
        func define() throws {
            statements += 1
            guard statements <= 64 else { throw Invalid.script }
            if try take(.word("let")) {
                let id = try name()
                try expect(.symbol(61))
                let value = try object(0)
                _ = freshName() // BAS allocates a temporary for each binding.
                try store(value,as:id)
            } else {
                try expect(.word("def"))
                let type = try name()
                guard type == "text" || type == "path" || type == "button" else { throw Invalid.script }
                let id = try name()
                let vector = type == "path"
                if try take(.symbol(40)) {
                    guard templates[id] != nil || templates.count < 24 else { throw Invalid.script }
                    let parameters = try fields(close:41,keys:nil)
                    let definition = try body(vector:vector,button:type == "button")
                    templates[id] = Template(names:parameters.order,defaults:parameters.values,body:definition)
                    objects[id] = nil
                    names.removeAll { $0 == id }
                } else {
                    try store(body(vector:vector,button:type == "button"),as:id)
                }
            }
            _ = try take(.symbol(59))
        }
        func target() throws -> String {
            guard try take(.symbol(40)) else { return try name() }
            let value = try object(0)
            try expect(.symbol(41))
            let id = freshName()
            try store(value,as:id)
            return id
        }
        func materialize(_ id:String) throws {
            guard let definition = objects[id],!Task.isCancelled else { throw Invalid.script }
            let vector = definition.vector
            var attributes:[String:Value] = [:]
            let allowed = Self.keys(vector:vector,button:definition.button)
            var metadata:[String:Argument] = [:]
            for (key,raw) in definition.fields {
                if allowed.contains(key) { attributes[key] = try checked(raw,key:key) }
                else { metadata[key] = raw }
            }
            var element = Element(name:id,attributes:attributes,metadata:metadata)
            element.button = definition.button
            element.typeFamily = .init(attributes["fontFamily"]?.text)
            if vector {
                // An empty BAS path is a valid timing placeholder. It has no
                // ink, cannot parent text and must not erase unrelated layers.
                // A non-empty d must still pass the restricted path parser.
                let d = attributes["d"]?.text ?? ""
                let path:CGPath
                if d.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    path = CGMutablePath()
                } else {
                    guard let parsed = paths[d] ?? Vector.makePath(d) else { throw Invalid.script }
                    paths[d] = parsed
                    path = parsed
                }
                var box:CGRect?
                if let view = attributes["viewBox"]?.text {
                    let tokens = view.split { $0 == "," || $0.isWhitespace }
                    let a = tokens.compactMap { Double($0) }
                    guard tokens.count == 4,a.count == 4,a.allSatisfy({ $0.isFinite && abs($0) <= 100000 }),
                          a[2] >= 0.001,a[3] >= 0.001 else { throw Invalid.script }
                    box = CGRect(x:a[0],y:a[1],width:a[2],height:a[3])
                }
                element.vector = Vector(path:path,box:box)
            }
            indices[id] = elements.count
            // BasTimeline.Node checks against the final type before resolving
            // overlapping channels. A stale scale must never suppress a path's x.
            let mutable = Self.mutableKeys(vector:vector,button:definition.button)
            element.events = (tracks[id] ?? []).filter { mutable.contains($0.key) }
            elements.append(element)
        }
        func sequence(_ start:Int,_ depth:Int) throws -> Int {
            guard depth < 8 else { throw Invalid.script }
            var cursor = start
            repeat {
                if try take(.symbol(123)) {
                    let first = cursor
                    repeat {
                        let end = try sequence(first,depth+1)
                        cursor = max(cursor,end)
                    } while token != .symbol(125)
                    try advance()
                } else {
                    try expect(.word("set"))
                    let id = try target()
                    guard let definition = objects[id],order < 96 else { throw Invalid.script }
                    let attrs = try animation(vector:definition.vector,button:definition.button)
                    let end = cursor + (try duration())
                    guard end <= 300000 else { throw Invalid.script }
                    var easing:Ease = .linear
                    if try take(.symbol(44)) { easing = try ease() }
                    if let value = attrs[definition.button ? "text" : "content"]?.text { animated.append(value) }
                    guard (tracks[id]?.count ?? 0) + attrs.count <= 128 else { throw Invalid.script }
                    for (key,value) in attrs {
                        tracks[id,default:[]].append(Event(key:key,value:value,first:cursor,end:end,
                                                         order:order,ease:value.ease ?? easing))
                    }
                    ends[id] = max(ends[id] ?? 0,end)
                    order += 1
                    cursor = end
                }
            } while try take(.word("then"))
            return cursor
        }
        func compile(_ source:String) throws -> BasScene {
            try advance()
            while token != .end {
                guard !Task.isCancelled else { throw Invalid.script }
                if token == .word("def") || token == .word("let") { try define() }
                else { _ = try sequence(0,0) }
            }
            for id in names { try materialize(id) }
            var roots:[Int] = [],texts:[String] = []
            // Color filtering includes the original transitions even if a
            // later definition or a simultaneous event masks them at render time.
            let coloredBorder = elements.contains { $0.coloredBorder }
            let colorful = elements.contains { $0.colorful } || tracks.values.contains { events in
                events.contains { $0.key == "color" && $0.value.number != 16777215 }
            }
            let ordered = elements.indices.sorted { a,b in
                let za = elements[a].number("zIndex"),zb = elements[b].number("zIndex")
                return za == zb ? a < b : za < zb
            }
            for i in ordered {
                if let parent = elements[i].attributes["parent"]?.text {
                    // BasTimeline leaves an orphan and its descendants unreachable.
                    // Keep the other roots and retain the original filter text.
                    guard let j = indices[parent],elements[j].vector == nil,!elements[j].button else { continue }
                    elements[j].children.append(i)
                } else { roots.append(i) }
            }
            for i in elements.indices {
                var element = elements[i]
                if element.vector == nil { texts.append(element.content) }
                var ancestor = element.attributes["parent"]?.text
                var depth = 0
                while let id = ancestor {
                    guard depth < 6 else { throw Invalid.script }
                    guard let j = indices[id],elements[j].vector == nil,!elements[j].button else { break }
                    guard j != i else { throw Invalid.script }
                    ancestor = elements[j].attributes["parent"]?.text
                    depth += 1
                }
                element.duration = element.attributes["duration"].map { Int($0.number) } ?? ends[element.name] ?? 4000
                let events = element.events
                element.events = events.filter { candidate in !events.contains { $0.masks(candidate) } }
                    .sorted { a,b in a.first == b.first ? a.order < b.order : a.first < b.first }
                let channels = Dictionary(grouping:element.events,by:\.key)
                element.tracks = channels.values.map { Track(events:$0) }
                elements[i] = element
            }
            let text = (texts+animated).joined(separator:"\n")
            guard let duration = elements.map(\.duration).max(),duration > 0,text.utf8.count <= 8192 else { throw Invalid.script }
            return BasScene(source:source,elements:elements,roots:roots,duration:duration,content:text,
                            colorful:colorful,coloredBorder:coloredBorder)
        }
    }
}

// Only ordinary rows are shifted by the user's offset. Next wake times from
// the two windows must be compared on the unshifted media timeline.
struct DanmakuPlaybackTime:Sendable {
    let media,offset:Double
    init(media:Double,offset:Double = 0) {
        self.media = media.isFinite ? max(0,media) : 0
        self.offset = offset.isFinite ? max(-60,min(60,offset)) : 0
    }
    // A positive delay must keep rows at timestamp zero pending.
    // Segment selection and tap ownership still use nonnegative media time.
    var ordinaryCursor:Double { media - offset }
    var standard:Double { max(0,ordinaryCursor) }
    func next(ordinary:Double?,advanced:Double?) -> Double? {
        let shifted = ordinary.map { $0+offset }
        if let shifted,let advanced { return min(shifted,advanced) }
        return shifted ?? advanced
    }
}

extension AdvancedDanmaku {
    // The upstream window includes both 100 ms shoulders. Progress clamps
    // independently for translation and alpha, including after a late delay.
    var displayWindow:(Double,Double) {
        let start = Double(startTimeMs)
        return ((start-100)/1000,(start+Double(durationMs)+100)/1000)
    }
    // DanmakuManager styles the authored 25 sp caption first. The user's
    // AdvancedDanmakuOverlay scale is independent of the plugin size limit.
    static func styledBase(_ pluginScale:Double) -> Double {
        guard pluginScale.isFinite,pluginScale > 0,abs(Float(pluginScale)-1) > 0.01 else { return 25 }
        return min(120,max(8,25 * pluginScale))
    }
    static func fontSize(scale:Double,pluginScale:Double = 1) -> CGFloat {
        styledBase(pluginScale) * (scale.isFinite ? min(2,max(0.3,scale)) : 1)
    }
    struct Placement {
        let center:CGPoint
        let alpha,degrees:Double
    }
    func placement(media:Double,bounds:CGRect,text:CGSize) -> Placement? {
        let (start,end) = displayWindow
        guard media >= start,media <= end else { return nil }
        // Restore exact millisecond timestamps after Double seconds round
        // down by one ULP. Keep genuine sub-millisecond samples before a
        // delay boundary on the earlier frame, also when seeking backwards.
        let ms = media*1000
        let whole = ms.rounded()
        let clock = abs(ms-whole) <= ms.ulp ? whole : ms
        guard let elapsed = Int(exactly:(clock - Double(startTimeMs)).rounded(.down)) else { return nil }
        let point = position(at:elapsed)
        // graphicsLayer translates from the top left and rotates about the
        // center. Upstream keeps rotateY in the model without flattening text.
        let center = CGPoint(x:bounds.minX + point.x*bounds.width + text.width/2,
                             y:bounds.minY + point.y*bounds.height + text.height/2)
        return Placement(center:center,alpha:alpha(at:elapsed),degrees:rotateZ.truncatingRemainder(dividingBy:360))
    }
}

// One display link drives both canvases. Preserve every ordinary frame while
// holding only the mode 7 timestamp between permitted VSync boundaries.
struct DanmakuFramePulse {
    private(set) var serial:UInt = 0
    private var last:Double?
    private var generation:UInt?
    private var special:Double?

    static func interval(thermal:DanmakuRenderPolicy.Thermal,count:Int) -> Double {
        switch thermal {
        case .normal: return 0
        case .elevated: return count > 12 ? 0.029166667 : 0.014583333
        case .critical: return 0.029166667
        }
    }
    mutating func step(timestamp:Double,media:Double,jump:UInt,thermal:DanmakuRenderPolicy.Thermal,count:Int) {
        serial &+= 1
        guard count > 0,thermal != .normal,timestamp.isFinite,media.isFinite else {
            last = nil
            special = nil
            return
        }
        if generation == jump,let last,timestamp >= last,
           timestamp-last < Self.interval(thermal:thermal,count:count) { return }
        generation = jump
        last = timestamp
        special = media
    }
    func specialTime(moving:Bool,jump:UInt,media:Double) -> Double? {
        guard moving,jump == generation,let special,abs(special-media) < 0.25 else { return nil }
        return special
    }
}
