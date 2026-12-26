// GPL-3.0 · DanmakuPlaybackSyncPolicy, AdvancedDanmakuOverlay,
// SpecialDanmakuThermalPolicy (BiliPai 687).
import Foundation
import CoreGraphics


// BiliPai 697 · BasModels / BasLexer / BasScriptParser / BasTimeline.
// Only retained text and vector data enter this subset. Unknown commands,
// targets, templates and unsupported transforms fail the whole row.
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
                for _ in 0..<26 {
                    let mid = (low+high)/2
                    if curve(mid,x1,x2) < t { low = mid } else { high = mid }
                }
                return curve((low+high)/2,y1,y2)
            }
        }
    }
    // A fresh immutable path is copied out of the bounded SVG scanner.
    struct Vector:@unchecked Sendable {
        let path:CGPath
        let box:CGRect?
    }
    struct Event:Sendable {
        let key:String
        let value:Value
        let first,end,order:Int
        let ease:Ease
        func masks(_ earlier:Self) -> Bool {
            guard order > earlier.order else { return false }
            let transform = ["x","y","rotateZ","scale"]
            guard key == earlier.key || (transform.contains(key) && transform.contains(earlier.key)) else { return false }
            if first == end && earlier.first == earlier.end { return first == earlier.first }
            if first == end { return first >= earlier.first && first < earlier.end }
            if earlier.first == earlier.end { return earlier.first >= first && earlier.first < end }
            return first < earlier.end && earlier.first < end
        }
    }
    struct Element:Sendable {
        let name:String
        var attributes:[String:Value]
        var vector:Vector?
        var duration = 4000
        var events:[Event] = []
        var children:[Int] = []
        func number(_ key:String,_ fallback:Double = 0) -> Double { attributes[key]?.number ?? fallback }
        var content:String { attributes["content"]?.text ?? "请输入内容" }
        var colorful:Bool {
            if vector != nil {
                return (number("fillAlpha",1) > 0 && number("fillColor",16777215) != 16777215) ||
                    (number("borderWidth") > 0 && number("borderAlpha",1) > 0 && number("borderColor") != 16777215)
            }
            return number("color",16777215) != 16777215 || events.contains { $0.key == "color" && $0.value.number != 16777215 }
        }
        struct Frame {
            var x,y,scale,alpha,degrees,font:Double
            var color:Int
            var text:String
        }
        // Tracks are replayable in either direction. Simultaneous transform
        // conflicts were removed once, before this scene entered the window.
        func frame(_ ms:Int,width:Double,height:Double,stage:Double) -> Frame? {
            guard ms >= 0,ms < duration else { return nil }
            var pose = Frame(x:attributes["x"]?.resolve(width) ?? 0,y:attributes["y"]?.resolve(height) ?? 0,
                scale:number("scale",1),alpha:number("alpha",1),degrees:number("rotateZ"),
                font:attributes["fontSize"]?.resolve(stage) ?? 25,color:Int(number("color",16777215)),text:content)
            for event in events {
                if event.first > ms { break }
                let destination = event.value
                if event.key == "content" { pose.text = destination.text ?? content;continue }
                if event.key == "fontSize" { pose.font = destination.resolve(stage);continue }
                let p = ms >= event.end ? 1.0 : event.ease.map(Double(ms-event.first)/Double(event.end-event.first))
                func blend(_ start:Double,_ span:Double = 100) -> Double {
                    start + (destination.resolve(span)-start)*p
                }
                switch event.key {
                case "x":pose.x = blend(pose.x,width)
                case "y":pose.y = blend(pose.y,height)
                case "alpha":pose.alpha = blend(pose.alpha)
                case "scale":pose.scale = blend(pose.scale)
                case "rotateZ":pose.degrees = blend(pose.degrees)
                case "color":
                    var rgb = 0
                    for shift in [16,8,0] {
                        let a = (pose.color >> shift) & 255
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
    private let source:String
    let elements:[Element]
    let roots:[Int]
    let duration:Int
    let content:String
    let colorful:Bool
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
        case word(String),string(String),number(Double),time(Int),symbol(UInt8),end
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
                  n.isFinite,n <= 16777215 else { throw Invalid.script }
            return n
        }
        func numeric() throws -> Token {
            if current == 48,i+1 < data.count,data[i+1] == 120 || data[i+1] == 88 {
                i += 2
                let first = i
                while digit || (65...70).contains(current) || (97...102).contains(current) { i += 1 }
                guard i-first <= 8,let value = UInt32(String(decoding:data[first..<i],as:UTF8.self),radix:16),
                      value <= 0xffffff else { throw Invalid.script }
                return .number(Double(value))
            }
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
            guard total <= 300000 else { throw Invalid.script }
            return last < 0 ? .number(n) : .time(Int(total))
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
                guard "=[]{},;%+-".utf8.contains(c) else { throw Invalid.script }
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
        var ends:[Int:Int] = [:]
        var order = 0
        var animated:[String] = []
        static let transforms:Set<String> = ["x","y","scale","alpha","rotateZ","content","fontSize","color"]
        static let base:Set<String> = ["x","y","scale","alpha","zIndex","duration","width","height"]
        static let labels:Set<String> = ["content","parent","d","viewBox","fontFamily"]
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
        func value(_ key:String) throws -> Value {
            if key == "duration" { return Value(number:Double(try duration())) }
            if Self.labels.contains(key) {
                let label:String
                if case let .string(value) = token { label = value;try advance() }
                else { label = try name() }
                guard label.utf8.count <= (key == "d" ? 8192 : 768),
                      key != "content" || label.filter({ $0.isNewline }).count < 16 else { throw Invalid.script }
                return Value(number:0,text:label)
            }
            let negative = try take(.symbol(45))
            if !negative { _ = try take(.symbol(43)) }
            guard case let .number(raw) = token else { throw Invalid.script }
            try advance()
            let percent = try take(.symbol(37))
            let n = negative ? -raw : raw
            if ["color","fillColor","borderColor","strokeColor"].contains(key) {
                guard !percent,n >= 0,n.rounded() == n else { throw Invalid.script }
            } else if abs(n) > 100000 { throw Invalid.script }
            if key == "rotateX" || key == "rotateY" {
                guard n == 0 else { throw Invalid.script }
            }
            return Value(number:n,percent:percent)
        }
        func block(vector:Bool,animation:Bool) throws -> [String:Value] {
            try expect(.symbol(123))
            var keys = Self.base
            if vector { keys.formUnion(["fillColor","fillAlpha","borderColor","borderAlpha","borderWidth","viewBox","d"]) }
            else {
                keys.formUnion(Self.transforms)
                keys.formUnion(["anchorX","anchorY","parent","fontFamily","bold","textShadow","strokeWidth","strokeColor","rotateX","rotateY"])
            }
            if animation { keys = vector ? ["x","y","alpha"] : Self.transforms }
            var result:[String:Value] = [:]
            while try !take(.symbol(125)) {
                let key = try name()
                guard keys.contains(key) else { throw Invalid.script }
                try expect(.symbol(61))
                let array = try take(.symbol(91))
                var item = try value(key)
                if array {
                    guard animation else { throw Invalid.script }
                    try expect(.symbol(44))
                    item.ease = try ease()
                    try expect(.symbol(93))
                }
                result[key] = item
                _ = try take(.symbol(59))
            }
            return result
        }
        func define() throws {
            let binding = try take(.word("let"))
            let type:String
            let id:String
            if binding {
                id = try name()
                try expect(.symbol(61))
                type = try name()
            } else {
                try expect(.word("def"))
                type = try name()
                id = try name()
            }
            guard indices[id] == nil,elements.count < 24 else { throw Invalid.script }
            var attributes:[String:Value] = [:]
            var vector = type == "path"
            if !vector && type != "text" {
                guard binding,let original = indices[type] else { throw Invalid.script }
                attributes = elements[original].attributes
                vector = elements[original].vector != nil
            }
            let local = try block(vector:vector,animation:false)
            attributes.merge(local) { _,replacement in replacement }
            var element = Element(name:id,attributes:attributes)
            if vector {
                guard let d = attributes["d"]?.text,
                      let path = paths[d] ?? MaskDrawing.basPath(d) else { throw Invalid.script }
                paths[d] = path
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
            elements.append(element)
            _ = try take(.symbol(59))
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
                    let id = try name()
                    guard let i = indices[id],order < 96 else { throw Invalid.script }
                    let attrs = try block(vector:elements[i].vector != nil,animation:true)
                    let end = cursor + (try duration())
                    guard end <= 300000 else { throw Invalid.script }
                    var easing:Ease = .linear
                    if try take(.symbol(44)) { easing = try ease() }
                    if let value = attrs["content"]?.text { animated.append(value) }
                    guard elements[i].events.count + attrs.count <= 128 else { throw Invalid.script }
                    for (key,value) in attrs {
                        elements[i].events.append(Event(key:key,value:value,first:cursor,end:end,
                                                       order:order,ease:value.ease ?? easing))
                    }
                    ends[i] = max(ends[i] ?? 0,end)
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
            var roots:[Int] = [],texts:[String] = []
            let colorful = elements.contains { $0.colorful }
            let ordered = elements.indices.sorted { a,b in
                let za = elements[a].number("zIndex"),zb = elements[b].number("zIndex")
                return za == zb ? a < b : za < zb
            }
            for i in ordered {
                if let parent = elements[i].attributes["parent"]?.text {
                    guard let j = indices[parent],elements[j].vector == nil else { throw Invalid.script }
                    elements[j].children.append(i)
                } else { roots.append(i) }
            }
            for i in elements.indices {
                var element = elements[i]
                if element.vector == nil { texts.append(element.content) }
                var ancestor = element.attributes["parent"]?.text
                var depth = 0
                while let id = ancestor {
                    guard let j = indices[id],depth < 6 else { throw Invalid.script }
                    ancestor = elements[j].attributes["parent"]?.text
                    depth += 1
                }
                element.duration = element.attributes["duration"].map { Int($0.number) } ?? ends[i] ?? 4000
                let events = element.events
                element.events = events.filter { candidate in !events.contains { $0.masks(candidate) } }
                    .sorted { a,b in a.first == b.first ? a.order < b.order : a.first < b.first }
                elements[i] = element
            }
            let text = (texts+animated).joined(separator:"\n")
            guard let duration = elements.map(\.duration).max(),duration > 0,text.utf8.count <= 8192 else { throw Invalid.script }
            return BasScene(source:source,elements:elements,roots:roots,duration:duration,content:text,colorful:colorful)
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
    static func fontSize(scale:Double) -> CGFloat {
        25 * (scale.isFinite ? min(2,max(0.3,scale)) : 1)
    }
    struct Placement {
        let center:CGPoint
        let alpha,degrees:Double
    }
    func placement(media:Double,bounds:CGRect,text:CGSize) -> Placement? {
        let (start,end) = displayWindow
        guard media >= start,media <= end,
              let elapsed = Int(exactly:(media*1000 - Double(startTimeMs)).rounded(.down)) else { return nil }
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
