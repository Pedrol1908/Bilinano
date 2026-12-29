// GPL-3.0 · DanmakuDensity, RenderClock, DanmakuController and DanmakuOverlayViewPolicy.
import Foundation
import CoreGraphics
#if canImport(zlib)
import zlib
#endif

// DanmakuConfig.resolveRenderConfig / resolveEffectiveDanmakuDisplayAreaRatio.
// Apply the configured fraction to the viewport once. Reserving a hot bar
// consumes rows at the top and cannot push bottom-pinned text down.
struct DanmakuDisplayBand {
    let visible:BulletChrome.Band
    private let lowerLimit:Double

    init(size:CGSize,available:BulletChrome.Band,area:Double,fill:Bool,
         captions:CaptionPlacementPolicy.Hit?,panels:CaptionPlacementPolicy.Space?) {
        let fraction = fill || !area.isFinite ? 1 : min(1,max(0.1,area))
        let limit = available.top + max(0,available.height) * fraction
        lowerLimit = limit
        var top = available.top
        var bottom = available.bottom
        if let panels,panels.current(size,portrait:false),panels.bottom > 0 {
            bottom = min(bottom,Double(size.height-panels.bottom)-8)
        }
        // The two captions can wrap independently. Their measured union
        // only affects the current player, never the previous window size.
        if let captions,abs(captions.owner.size.width-size.width) < 1,
           abs(captions.owner.size.height-size.height) < 1 {
            let pair = captions.second.map { captions.box.union($0) } ?? captions.box
            let upper = Double(pair.minY)-4,lower = Double(pair.maxY)+4
            if !pair.isEmpty,upper.isFinite,lower.isFinite,upper < bottom,lower > top {
                // Keep one continuous bank of lanes. A caption dragged into
                // the middle leaves the larger side of the selected area.
                let end = min(limit,bottom)
                let above = max(0,min(end,upper)-top)
                let below = max(0,end-max(top,lower))
                if above > below || (above == below && !captions.owner.top) {
                    bottom = min(bottom,upper)
                } else { top = min(bottom,max(top,lower)) }
            }
        }
        visible = .init(top:top,bottom:max(top,bottom))
    }
    func rows(after hotBar:Double) -> BulletChrome.Band {
        let end = max(visible.top,min(visible.bottom,lowerLimit))
        let slot = hotBar.isFinite ? max(0,hotBar) : 0
        return .init(top:min(end,visible.top+slot),bottom:end)
    }
}

// WebMaskParser / PlayerInfoResponse. Bytes and times belong to one player
// incarnation. Never reuse a signed file URL across a CID or account change.
enum OfficialMask {
    static let limit = 16 * 1024 * 1024
    struct Target:Equatable,Sendable {
        let session:UUID
        let key:String
        let cid:Int
    }
    // Keep just one successful webmask for this playback incarnation.
    // Invalidating a pending fetch must also reject a late same-CID result.
    struct SessionCache:Sendable {
        private var reader:MaskReader?
        private(set) var generation = UUID()
        func cached(for target:Target) -> MaskReader? {
            guard let reader,reader.target == target else { return nil }
            return reader
        }
        mutating func store(_ value:MaskReader,for target:Target,generation:UUID) -> Bool {
            guard generation == self.generation,value.target == target else { return false }
            reader = value
            return true
        }
        mutating func clear() {
            reader = nil
            generation = UUID()
        }
    }
    struct Source:Equatable,Sendable {
        let target:Target
        let url:URL
        let fps:Int
        init?(_ info:Wire,target:Target) {
            let mask = info["dm_mask"]
            guard target.cid > 0,mask["cid"].int == 0 || mask["cid"].int == target.cid,
                  let address = OfficialMask.address(mask["mask_url"].text) else { return nil }
            self.target = target
            url = address
            fps = min(60,max(1,mask["fps"].int))
        }
    }
    static func address(_ text:String) -> URL? {
        let raw = text.trimmed
        guard !raw.isEmpty,raw.utf8.count <= 4096,!raw.contains("\\"),
              var components = URLComponents(string:raw.hasPrefix("//") ? "https:" + raw : raw),
              let host = components.host?.lowercased(),!host.isEmpty,
              host.hasSuffix(".hdslb.com") || host.hasSuffix(".bilivideo.com") || host.hasSuffix(".bilibili.com"),
              components.user == nil,components.password == nil,components.fragment == nil,
              components.scheme == "https" || components.scheme == "http",
              components.port == nil || components.port == 443,!components.path.isEmpty else { return nil }
        components.scheme = "https"
        return components.url
    }
    struct Chunk:Equatable,Sendable {
        let start,end:Int
        let bytes:Range<Int>
    }
    private static func read(_ data:Data,_ offset:Int) -> Int {
        let i = data.startIndex + offset
        return Int(data[i]) << 24 | Int(data[i+1]) << 16 | Int(data[i+2]) << 8 | Int(data[i+3])
    }
    static func index(_ data:Data) -> [Chunk] {
        guard data.count >= 32,data.count <= limit,data.prefix(4) == Data("MASK".utf8),
              read(data,4) == 1 else { return [] }
        let count = read(data,12)
        guard (1...20000).contains(count),16 + count*16 <= data.count else { return [] }
        var result:[Chunk] = []
        for i in 0..<count {
            let base = 16 + i*16
            let start = max(0,Int(Int32(truncatingIfNeeded:read(data,base+4))))
            let offset = read(data,base+12)
            let next = i+1 < count ? read(data,base+28) : data.count
            let time = i+1 < count ? read(data,base+20) : 0
            guard offset >= 16+count*16,offset < next,next <= data.count,
                  time <= Int(Int32.max) else { return [] }
            result.append(Chunk(start:start,end:time > start ? time : start+10000,bytes:offset..<next))
        }
        return result
    }
    static func inflateChunk(_ compressed:Data,budget:Int = OfficialMask.limit) -> Data? {
        #if canImport(zlib)
        guard compressed.count >= 18,compressed.count <= limit,compressed.prefix(3) == Data([31,139,8]) else { return nil }
        let count = compressed.suffix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard (1...limit).contains(count),count <= budget else { return nil }
        var stream = z_stream()
        guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data(count:count+1)
        let status:Int32 = compressed.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (raw:UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = raw.bindMemory(to:Bytef.self).baseAddress
                stream.avail_out = uInt(raw.count)
                return inflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END,Int(stream.total_out) == count,stream.avail_in == 0 else { return nil }
        output.removeLast()
        return output
        #else
        return nil
        #endif
    }
    static func svg(_ payload:Data) -> Data? {
        let prefix = Data("data:image/svg+xml;base64,".utf8)
        let clean = payload.drop(while:{ $0 <= 32 })
        let start = String(decoding:clean.prefix(5),as:UTF8.self).lowercased()
        if start.hasPrefix("<svg") || start == "<?xml" { return Data(clean) }
        guard let range = clean.range(of:prefix) else { return nil }
        let text = clean[range.upperBound...].prefix { b in
            (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 43 || b == 47 || b == 61
        }
        guard !text.isEmpty else { return nil }
        return Data(base64Encoded:Data(text))
    }
    struct Frame:Sendable {
        let start,end:Int
        let image:MaskDrawing
    }
    static func frames(_ data:Data,chunk:Chunk,fps:Int) -> [Frame] {
        guard data.count <= limit else { return [] }
        var result:[Frame] = []
        var offset = 0
        var count = 0
        while offset+12 <= data.count,count < 1200 {
            guard !Task.isCancelled else { return [] }
            let size = read(data,offset)
            let start = max(0,Int(Int32(truncatingIfNeeded:read(data,offset+8))))
            offset += 12
            guard size > 0,size <= data.count-offset else { break }
            let begin = offset
            offset += size
            count += 1
            let next = offset+12 <= data.count ? read(data,offset+8) : 0
            let fallback = start + 1000 / min(60,max(1,fps))
            let end = next > start && next <= Int(Int32.max) ? next : (chunk.end > start ? chunk.end : fallback)
            guard size <= 512*1024,start >= chunk.start,start <= chunk.end,
                  let xml = svg(data.subdata(in:(data.startIndex+begin)..<(data.startIndex+offset))),
                  let drawing = MaskDrawing.decode(xml) else { continue }
            // A final sample exactly on the chunk boundary still lasts
            // a frame. A following chunk's newer sample wins the lookup.
            let until = start < chunk.end ? min(end,chunk.end) : fallback
            result.append(Frame(start:start,end:until,image:drawing))
        }
        return result
    }
    struct Window:Sendable {
        let target:Target
        let frames:[Frame]
        func drawing(at media:Double) -> MaskDrawing? {
            guard let ms = OfficialMask.position(media) else { return nil }
            var low = 0,high = frames.count
            while low < high {
                let mid = (low+high)/2
                if frames[mid].start <= ms { low = mid+1 } else { high = mid }
            }
            guard low > 0,ms < frames[low-1].end else { return nil }
            return frames[low-1].image
        }
    }
    static func position(_ media:Double) -> Int? {
        guard media.isFinite,media >= 0,media <= Double(Int32.max)/1000 else { return nil }
        return Int(media*1000)
    }
}

// Cache parsed geometry only around the current player time. When seeking,
// publish a new window atomically. The SVG parser never runs on MainActor.
actor MaskReader {
    nonisolated let target:OfficialMask.Target
    private let data:Data
    private let index:[OfficialMask.Chunk]
    private let fps:Int
    private struct ChunkCache {
        let size:Int
        let frames:[OfficialMask.Frame]
    }
    private var cached:[Int:ChunkCache] = [:]
    init?(_ data:Data,source:OfficialMask.Source) {
        let parsed = OfficialMask.index(data)
        guard !parsed.isEmpty else { return nil }
        self.data = data
        index = parsed
        fps = source.fps
        target = source.target
    }
    func trimGeometry() { cached.removeAll() }
    func window(at time:Int) throws -> OfficialMask.Window {
        let range = max(0,time-10000)...(time+30000)
        let wanted = index.filter { $0.start <= range.upperBound && $0.end > range.lowerBound }
            .sorted { abs($0.start-time) < abs($1.start-time) }.prefix(12)
        var keep:[Int:ChunkCache] = [:]
        var budget = OfficialMask.limit
        for chunk in wanted {
            try Task.checkCancellation()
            let key = chunk.bytes.lowerBound
            let part:ChunkCache
            if let old = cached[key] { part = old }
            else {
                let lo = data.startIndex + chunk.bytes.lowerBound
                let hi = data.startIndex + chunk.bytes.upperBound
                guard let raw = OfficialMask.inflateChunk(data.subdata(in:lo..<hi),budget:budget) else { continue }
                part = ChunkCache(size:raw.count,frames:OfficialMask.frames(raw,chunk:chunk,fps:fps))
            }
            guard part.size <= budget else { continue }
            budget -= part.size
            keep[key] = part
        }
        try Task.checkCancellation()
        cached = keep
        // Decode nearby chunks first for the memory budget, but order ties
        // by file offset so a newer sample wins after a forward or back seek.
        let rows = keep.keys.sorted().flatMap { keep[$0]?.frames ?? [] }
        return OfficialMask.Window(target:target,frames:rows.sorted { $0.start < $1.start })
    }
}

// WebMaskSvgGeometry. These are the allowed regions, not the outlines of
// people. A path touching an edge still masks the rest of the full viewBox.
final class MaskDrawing:@unchecked Sendable {
    struct Shape {
        let path:CGPath
        let evenOdd:Bool
    }
    let bounds:CGRect
    let shapes:[Shape]
    private init(_ bounds:CGRect,_ shapes:[Shape]) { self.bounds = bounds; self.shapes = shapes }
    // BAS consumes only a local path string. No SVG document, resource
    // reference, URL, data URI or style is interpreted by this entry point.
    static func basPath(_ d:String) -> CGPath? {
        MaskSVG.basPath(d)
    }
    static func decode(_ xml:Data) -> MaskDrawing? {
        guard !xml.isEmpty,xml.count <= 512*1024,let text = String(data:xml,encoding:.utf8),
              !text.contains("\0"),!text.contains("<!DOCTYPE"),!text.contains("<!ENTITY") else { return nil }
        let parser = XMLParser(data:xml)
        let reader = MaskSVG()
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(),reader.valid,let bounds = reader.bounds,!reader.shapes.isEmpty else { return nil }
        return MaskDrawing(bounds,reader.shapes)
    }
    struct Placement:Sendable {
        let image:MaskDrawing
        let video:CGRect
        let flip:VideoFlip
        var transform:CGAffineTransform {
            let scaleX = flip.x * video.width / image.bounds.width,scaleY = flip.y * video.height / image.bounds.height
            return CGAffineTransform(a:scaleX,b:0,c:0,d:scaleY,
                tx:(flip.horizontal ? video.maxX : video.minX)-image.bounds.minX*scaleX,
                ty:(flip.vertical ? video.maxY : video.minY)-image.bounds.minY*scaleY)
        }
        func allows(_ point:CGPoint) -> Bool {
            guard video.contains(point) else { return true }
            let p = point.applying(transform.inverted())
            return image.shapes.contains { $0.path.contains(p,using:$0.evenOdd ? .evenOdd : .winding) }
        }
    }
    func placed(in video:CGRect,flip:VideoFlip = VideoFlip()) -> Placement? {
        guard video.width > 1,video.height > 1,video.origin.x.isFinite,video.origin.y.isFinite,
              video.width.isFinite,video.height.isFinite else { return nil }
        let placement = Placement(image:self,video:video,flip:flip)
        let map = placement.transform
        guard map.a.isFinite,abs(map.a) > 0,map.d.isFinite,abs(map.d) > 0,map.tx.isFinite,map.ty.isFinite,
              (map.a * map.d).isFinite,abs(map.a * map.d) > 0 else { return nil }
        return placement
    }
}

private final class MaskSVG:NSObject,XMLParserDelegate {
    private struct Scope {
        var transform = CGAffineTransform.identity
        var evenOdd = false
        var hidden = false
        var filled = true
    }
    private var stack:[Scope] = []
    private(set) var valid = true
    private(set) var bounds:CGRect?
    private(set) var shapes:[MaskDrawing.Shape] = []
    private var remaining = 24000
    private static func scanner(_ text:String) -> Scanner {
        let s = Scanner(string:text)
        s.locale = Locale(identifier:"en_US_POSIX")
        s.charactersToBeSkipped = CharacterSet(charactersIn:", \r\n\t")
        return s
    }
    private static func number(_ s:Scanner) -> CGFloat? {
        guard let value = s.scanDouble(),value.isFinite,abs(value) <= 1e7 else { return nil }
        return CGFloat(value)
    }
    private static func list(_ text:String,limit:Int) -> [CGFloat]? {
        let s = scanner(text)
        var values:[CGFloat] = []
        while !s.isAtEnd {
            guard values.count < limit,let n = number(s) else { return nil }
            values.append(n)
        }
        return values
    }
    private static func transform(_ text:String) -> CGAffineTransform? {
        let s = scanner(text)
        var combined = CGAffineTransform.identity
        var count = 0
        while !s.isAtEnd {
            count += 1
            guard count <= 32,let name = s.scanCharacters(from:.letters),s.scanString("(") != nil,
                  let raw = s.scanUpToString(")"),s.scanString(")") != nil,let a = list(raw,limit:6) else { return nil }
            let next:CGAffineTransform
            switch (name,a.count) {
            case ("translate",1),("translate",2):
                next = CGAffineTransform(translationX:a[0],y:a.count == 2 ? a[1] : 0)
            case ("scale",1),("scale",2):
                next = CGAffineTransform(scaleX:a[0],y:a.count == 2 ? a[1] : a[0])
            case ("matrix",6):
                next = CGAffineTransform(a:a[0],b:a[1],c:a[2],d:a[3],tx:a[4],ty:a[5])
            case ("rotate",1),("rotate",3):
                let x:CGFloat = a.count == 3 ? a[1] : 0,y:CGFloat = a.count == 3 ? a[2] : 0
                next = CGAffineTransform(translationX:x,y:y).rotated(by:a[0] * .pi / 180).translatedBy(x:-x,y:-y)
            default:return nil
            }
            combined = next.concatenating(combined)
        }
        return combined
    }
    // WebMaskSvgGeometry.viewBoxTransform. First map SVG user units
    // to its own viewport, then place that viewport in the AVKit picture.
    private static func viewport(_ box:[CGFloat],width:CGFloat,height:CGFloat,aspect:String?) -> CGAffineTransform? {
        guard box.count == 4,box[2] >= 1e-6,box[3] >= 1e-6,width >= 1e-6,height >= 1e-6 else { return nil }
        let parts = (aspect ?? "").split(whereSeparator:{ $0.isWhitespace }).filter { $0 != "defer" }
        let align = parts.first.map { String($0) } ?? "xMidYMid"
        let mode = parts.dropFirst().first.map { String($0) } ?? "meet"
        guard parts.count <= 2,mode == "meet" || mode == "slice",
              ["none","xMinYMin","xMinYMid","xMinYMax","xMidYMin","xMidYMid","xMidYMax",
               "xMaxYMin","xMaxYMid","xMaxYMax"].contains(align) else { return nil }
        var sx = width / box[2],sy = height / box[3]
        var dx:CGFloat = 0,dy:CGFloat = 0
        if align != "none" {
            let scale = mode == "slice" ? max(sx,sy) : min(sx,sy)
            let x:CGFloat = align.hasPrefix("xMin") ? 0 : (align.hasPrefix("xMax") ? 1 : 0.5)
            let y:CGFloat = align.hasSuffix("YMin") ? 0 : (align.hasSuffix("YMax") ? 1 : 0.5)
            dx = (width - box[2]*scale)*x
            dy = (height - box[3]*scale)*y
            sx = scale
            sy = scale
        }
        let tx = dx - box[0]*sx,ty = dy - box[1]*sy
        guard [sx,sy,tx,ty].allSatisfy({ $0.isFinite && abs($0) <= 1e7 }) else { return nil }
        return CGAffineTransform(a:sx,b:0,c:0,d:sy,tx:tx,ty:ty)
    }
    static func basPath(_ d:String) -> CGPath? {
        guard !d.isEmpty,d.utf8.count <= 8192 else { return nil }
        let parser = MaskSVG()
        parser.remaining = 512
        guard let path = parser.outline(d),!path.isEmpty else { return nil }
        let box = path.boundingBox
        guard [box.minX,box.minY,box.maxX,box.maxY].allSatisfy({ $0.isFinite && abs($0) <= 100000 }) else { return nil }
        return path.copy()
    }
    private func outline(_ text:String) -> CGPath? {
        let s = Self.scanner(text)
        let path = CGMutablePath()
        var current = CGPoint.zero,first = CGPoint.zero
        var cubic:CGPoint?,quad:CGPoint?
        var command:Character?
        while !s.isAtEnd {
            remaining -= 1
            guard remaining >= 0 else { return nil }
            let before = s.currentIndex
            if let c = s.scanCharacter(),c.isLetter { command = c }
            else { s.currentIndex = before }
            guard let c = command else { return nil }
            let relative = c.isLowercase
            let x = relative ? current.x : 0,y = relative ? current.y : 0
            func point() -> CGPoint? {
                guard let dx = Self.number(s),let dy = Self.number(s) else { return nil }
                return CGPoint(x:x+dx,y:y+dy)
            }
            let lastC = cubic,lastQ = quad
            cubic = nil
            quad = nil
            let name = c.uppercased()
            guard !path.isEmpty || name == "M" else { return nil }
            switch name {
            case "M","L":
                guard let p = point() else { return nil }
                if name == "M" {
                    path.move(to:p)
                    first = p
                    command = relative ? "l" : "L"
                } else { path.addLine(to:p) }
                current = p
            case "H","V":
                guard let value = Self.number(s) else { return nil }
                if name == "H" { current.x = x+value } else { current.y = y+value }
                path.addLine(to:current)
            case "C","S":
                let reflected = lastC.map { CGPoint(x:2*current.x-$0.x,y:2*current.y-$0.y) } ?? current
                guard let a = name == "C" ? point() : reflected,let b = point(),let p = point() else { return nil }
                path.addCurve(to:p,control1:a,control2:b)
                cubic = b
                current = p
            case "Q","T":
                let reflected = lastQ.map { CGPoint(x:2*current.x-$0.x,y:2*current.y-$0.y) } ?? current
                guard let a = name == "Q" ? point() : reflected,let p = point() else { return nil }
                path.addQuadCurve(to:p,control:a)
                quad = a
                current = p
            case "Z":
                path.closeSubpath()
                current = first
                command = nil
            default:return nil
            }
        }
        return path
    }
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,
                attributes attrs:[String:String] = [:]) {
        func reject() { valid = false; parser.abortParsing() }
        guard stack.count < 32,shapes.count < 1024 else { reject();return }
        var state = stack.last ?? Scope()
        let element = name.lowercased()
        if element == "defs" || element == "title" || element == "desc" || element == "metadata" { state.hidden = true }
        if state.hidden { stack.append(state);return }
        // Reject unimplemented composition instead of displaying an inverted
        // silhouette. No CSS, links, resources or embedded script are loaded.
        var properties = attrs
        for field in (attrs["style"] ?? "").split(separator:";") {
            let pair = field.split(separator:":",maxSplits:1)
            if pair.count == 2 { properties[String(pair[0]).trimmed] = String(pair[1]).trimmed }
        }
        guard properties["clip-path"] == nil,properties["mask"] == nil else { reject();return }
        if let v = properties["fill-rule"] { state.evenOdd = v.lowercased() == "evenodd" }
        if let v = properties["fill"] { state.filled = v != "none" && v != "transparent" }
        if properties["display"] == "none" || properties["visibility"] == "hidden" ||
            properties["opacity"] == "0" || properties["fill-opacity"] == "0" {
            state.hidden = true
        }
        if let text = attrs["transform"] {
            guard let change = Self.transform(text) else { reject();return }
            state.transform = change.concatenating(state.transform)
        }
        stack.append(state)
        if state.hidden { return }
        func n(_ key:String,_ fallback:CGFloat = 0) -> CGFloat {
            guard var raw = attrs[key] else { return fallback }
            if raw.hasSuffix("px") { raw.removeLast(2) }
            guard let value = Double(raw),value.isFinite,abs(value) <= 1e7 else { valid = false;return 0 }
            return CGFloat(value)
        }
        let shape:CGPath
        switch element {
        case "svg":
            guard stack.count == 1 else { reject();return }
            if let raw = attrs["viewBox"] {
                guard let v = Self.list(raw,limit:4),v.count == 4 else { reject();return }
                let w = attrs["width"] == "100%" ? v[2] : n("width",v[2])
                let h = attrs["height"] == "100%" ? v[3] : n("height",v[3])
                guard let mapping = Self.viewport(v,width:w,height:h,aspect:attrs["preserveAspectRatio"])
                else { reject();return }
                state.transform = mapping.concatenating(state.transform)
                stack[stack.count-1] = state
                bounds = CGRect(x:0,y:0,width:w,height:h)
            } else {
                let w = n("width",1920),h = n("height",1080)
                guard w >= 1e-6,h >= 1e-6 else { reject();return }
                bounds = CGRect(x:0,y:0,width:w,height:h)
            }
            return
        case "g":return
        case "path":
            guard let text = attrs["d"],let result = outline(text) else { reject();return }
            shape = result
        case "rect":
            let w = n("width"),h = n("height")
            guard w > 0,h > 0 else { return }
            shape = CGPath(rect:CGRect(x:n("x"),y:n("y"),width:w,height:h),transform:nil)
        case "circle","ellipse":
            let x = n("cx"),y = n("cy"),rx = n("rx",n("r")),ry = n("ry",n("r"))
            guard rx > 0,ry > 0 else { return }
            shape = CGPath(ellipseIn:CGRect(x:x-rx,y:y-ry,width:rx*2,height:ry*2),transform:nil)
        case "polygon","polyline":
            guard let v = Self.list(attrs["points"] ?? "",limit:remaining),v.count >= 6,v.count%2 == 0 else { reject();return }
            remaining -= v.count
            let p = CGMutablePath()
            p.move(to:CGPoint(x:v[0],y:v[1]))
            for i in stride(from:2,to:v.count,by:2) { p.addLine(to:CGPoint(x:v[i],y:v[i+1])) }
            p.closeSubpath()
            shape = p
        default:reject();return
        }
        guard state.filled,!shape.isEmpty else { return }
        var transform = state.transform
        guard [transform.a,transform.b,transform.c,transform.d,transform.tx,transform.ty].allSatisfy({ $0.isFinite && abs($0) <= 1e7 }),
              let path = shape.copy(using:&transform) else { reject();return }
        shapes.append(.init(path:path,evenOdd:state.evenOdd))
    }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}

// DanmakuConfig / DanmakuPlaybackSyncPolicy / DanmakuManager.
// The Android renderer animates in wall milliseconds. AVPlayer timestamps
// already advance at the media rate, so convert each lifetime back to media
// seconds exactly once. Ordinary speed never retimes the video or mode 7.
struct DanmakuFlow:Sendable,Equatable {
    static let defaultScroll = 8.0
    static let defaultPinned = 4.0
    var duration = DanmakuFlow.defaultScroll
    var pinnedDuration = DanmakuFlow.defaultPinned
    var speedFactor = 1.0
    var fixedVelocity = false
    var staticToScroll = false
    var displayScale = 1.0
    var playbackRate = 1.0

    static func factor(_ value:Double) -> Double {
        value.isFinite ? min(3,max(0.5,value)) : 1
    }
    static func label(_ value:Double) -> String {
        let speed = factor(value)
        if speed <= 0.7 { return "慢" }
        return speed >= 1.5 ? "快" : "中"
    }
    struct Timing:Sendable {
        let scrollMillis,pinnedMillis:Int
        let rate:Double
        let staticToScroll:Bool
        var scroll:Double { Double(scrollMillis) * rate / 1000 }
        var pinned:Double { Double(pinnedMillis) * rate / 1000 }
        var lookback:Double { staticToScroll ? scroll : max(scroll,pinned) }
        func isPinned(_ mode:Int) -> Bool { !staticToScroll && (mode == 4 || mode == 5) }
        func progress(_ elapsed:Double,pinned fixed:Bool) -> Double? {
            let lifetime = fixed ? pinned : scroll
            guard elapsed >= 0,elapsed < lifetime else { return nil }
            return elapsed / lifetime
        }
    }
    func timing(width:Double) -> Timing {
        func milliseconds(_ value:Double,fallback:Double) -> Int {
            let seconds = value.isFinite ? min(50,max(1,value)) : fallback
            return Int(Float(seconds) * 1000)
        }
        let base = milliseconds(duration,fallback:Self.defaultScroll)
        let fixed = milliseconds(pinnedDuration,fallback:Self.defaultPinned)
        let pixels = (width * displayScale).rounded()
        let ratio:Float = fixedVelocity && pixels.isFinite && pixels > 0
            ? min(2.5,max(0.75,Float(pixels) / 1080)) : 1
        // BiliPai b153a7191 truncates to milliseconds after applying the viewport.
        let scroll = max(1,Int(Float(base) / Float(Self.factor(speedFactor)) * ratio))
        let rate = playbackRate.isFinite && playbackRate > 0 ? min(8,max(0.1,playbackRate)) : 1
        let engineRate = Float(min(4,rate))
        func wall(_ ms:Int) -> Int {
            max(1,Int((Float(ms) / engineRate).rounded()))
        }
        return Timing(scrollMillis:wall(scroll),pinnedMillis:wall(fixed),rate:rate,staticToScroll:staticToScroll)
    }
}

// ScrollLine and ReverseScrollLayer. A wider trailing row crosses the
// same viewport faster. Reserve its extra width before sharing a lane.
struct DanmakuLane {
    var start:Double?
    var width = 0.0
    var reverse = false
    var held = false
    static func center(in bounds:CGRect,width:CGFloat,progress:Double,reverse:Bool) -> CGFloat? {
        guard bounds.minX.isFinite,bounds.maxX.isFinite,bounds.size.width > 0,width.isFinite,width > 0,
              progress.isFinite,progress >= 0,progress < 1 else { return nil }
        let travel = (bounds.width + width) * CGFloat(progress)
        let x = reverse ? bounds.minX - width/2 + travel : bounds.maxX + width/2 - travel
        return x.isFinite ? x : nil
    }
    func accepts(at time:Double,width next:Double,reverse incoming:Bool,viewport:Double,duration:Double) -> Bool {
        guard !held,time.isFinite,duration.isFinite,duration > 0,viewport.isFinite,viewport > 0,next.isFinite,next >= 0 else { return false }
        guard let start else { return true }
        let elapsed = time - start
        if elapsed >= duration { return true }
        guard reverse == incoming,elapsed >= 0 else { return false }
        return elapsed * (viewport + width) >= duration * (max(width,next) + 24)
    }
}

// SpecialDanmakuThermalPolicy, AdvancedDanmakuOverlay, BasDanmakuOverlay.
// Both use the same wall-clock tolerance, but count their own visible rows.
// Never sum the counts for the 12-object threshold.
struct SpecialDanmakuSchedule {
    typealias Tier = DanmakuRenderPolicy.Thermal
    struct Counts:Equatable,Sendable {
        let advanced,bas:Int
        var total:Int { advanced+bas }
        init(advanced:Int = 0,bas:Int = 0) {
            self.advanced = min(13,max(0,advanced))
            self.bas = min(13,max(0,bas))
        }
        init(_ rows:[Bullet]) {
            var moving = 0,scenes = 0
            for row in rows {
                if row.bas != nil { scenes += 1 }
                else if row.advanced != nil { moving += 1 }
                if scenes >= 13,moving >= 13 { break }
            }
            self.init(advanced:moving,bas:scenes)
        }
    }
    struct Times:Equatable,Sendable {
        var advanced:Double?
        var bas:Double?
    }
    // AdvancedDanmakuOverlay and BasDanmakuOverlay sample both membership
    // and the scene clock together. Our thermal clock can be held across
    // several live membership updates. A newly active scene must never use a
    // frame from before its own start, nor a future frame after a rewind.
    struct Paint:Equatable,Sendable {
        struct Layer:Equatable,Sendable {
            private(set) var count = 0
            private(set) var time = 0.0
            mutating func include(start:Double,media:Double,held:Double?) {
                let requested = held.flatMap { $0.isFinite ? $0 : nil } ?? media
                let valid = min(media,max(start,requested))
                time = count == 0 ? valid : max(time,valid)
                count += 1
            }
        }
        private(set) var advanced = Layer()
        private(set) var bas = Layer()
        init(_ rows:[Bullet],media:Double,held:Times) {
            guard media.isFinite else { return }
            for row in rows {
                if row.bas != nil {
                    bas.include(start:row.start,media:media,held:held.bas)
                } else if let spec = row.advanced {
                    advanced.include(start:spec.displayWindow.0,media:media,held:held.advanced)
                }
            }
        }
    }
    private var moving = DanmakuFramePulse()
    private var scenes = DanmakuFramePulse()
    private var revision:UUID?
    private var thermal:Tier?
    private var last = Counts()

    mutating func step(timestamp:Double,media:Double,jump:UInt,revision:UUID,thermal:Tier,counts:Counts) {
        if self.revision != revision || self.thermal != thermal {
            moving = DanmakuFramePulse()
            scenes = DanmakuFramePulse()
        }
        self.revision = revision
        self.thermal = thermal
        last = counts
        // Both calls advance the ordinary canvas pulse, including at normal
        // temperature and with no active authored rows. No extra timer.
        moving.step(timestamp:timestamp,media:media,jump:jump,thermal:thermal,count:counts.advanced)
        scenes.step(timestamp:timestamp,media:media,jump:jump,thermal:thermal,count:counts.bas)
    }
    func times(playing:Bool,jump:UInt,revision:UUID,thermal:Tier,media:Double) -> Times {
        guard playing,thermal != .normal,self.thermal == thermal,self.revision == revision else { return Times() }
        return Times(advanced:moving.specialTime(moving:last.advanced > 0,jump:jump,media:media),
                     bas:scenes.specialTime(moving:last.bas > 0,jump:jump,media:media))
    }
}

struct DanmakuRenderPolicy {
    // Authored coordinates are relative to the video in the content overlay.
    // AVKit can finish fitting the video after the last paused SwiftUI update.
    struct Placement:Equatable {
        let rect:CGRect
        let overlay:CGSize
        init?(_ rect:CGRect,overlay:CGSize) {
            guard rect.origin.x.isFinite,rect.origin.y.isFinite,rect.width.isFinite,rect.height.isFinite,
                  overlay.width.isFinite,overlay.height.isFinite,rect.width > 1,rect.height > 1,
                  overlay.width > 1,overlay.height > 1,!rect.isNull,!rect.isInfinite else { return nil }
            self.rect = rect
            self.overlay = overlay
        }
    }

    // Compare submission order, never media time. A new playhead can move
    // backwards and the same segment revision can be drawn with new filters.
    struct FrameOrder {
        private var newest:UInt64 = 0
        mutating func accept(_ issued:UInt64) -> Bool {
            guard issued >= newest else { return false }
            newest = issued
            return true
        }
    }

    enum Load:Equatable { case idle, active, sparse }
    enum Preference:Int,Equatable { case automatic, saving, smooth }
    enum Thermal:Equatable { case normal, elevated, critical }
    private(set) var load = Load.idle
    private var sparseSince:Double?
    private var elapsed = 0.0
    private var last:Double?

    // Use monotonic wall time only while playing. Neither a 2x rate nor time spent
    // paused counts twice towards the three-second sparse window.
    mutating func running(_ playing:Bool,now:Double) {
        guard now.isFinite else { return }
        if let last { elapsed += max(0,now - last) }
        last = playing ? max(now,last ?? now) : nil
    }
    mutating func reset() { self = Self() }
    mutating func draw(visible:Int,now:Double,delay:Int = 0) {
        running(true,now:now)
        if visible == 0 && delay != 0 {
            if delay < 0 || delay >= 3000 {
                load = .idle
                sparseSince = nil
            } else if load == .idle {
                load = .active
                sparseSince = nil
            }
            return
        }
        if visible >= 6 {
            sparseSince = nil
            load = .active
            return
        }
        guard load != .sparse else { return }
        load = .active
        if visible > 3 { sparseSince = nil }
        else if let sparseSince {
            if elapsed - sparseSince >= 3000 { load = .sparse }
        } else { sparseSince = elapsed }
    }

    // Times in the filtered timeline are seconds. The rendering scheduler uses
    // wall milliseconds and resumes half a 160 ms interval before the next row.
    static func delay(visible:Int,time:Double,next:Double?,speed:Double) -> Int {
        guard visible == 0 else { return 0 }
        guard let next,next.isFinite,time.isFinite else { return -1 }
        let rate = speed.isFinite && speed > 0 ? speed : 1
        let millis = (next - time) * 1000 / rate
        guard millis > 160 else { return 0 }
        guard let valid = Int(exactly:millis.rounded(.down)) else { return -1 }
        return valid > 160 ? valid - 80 : 0
    }

    static func target(load:Load,playing:Bool,peak:Double,fps:Double,speed:Double,
                       preference:Preference = .automatic,thermal:Thermal = .normal,
                       supports90:Bool = false,jank:Bool = false) -> Double {
        guard playing,peak.isFinite,peak > 1,load != .idle || preference != .automatic else { return 0 }
        let rate = speed.isFinite && speed > 0 ? speed : 1
        let effective = fps.isFinite && fps > 1 ? min(240,max(1,fps * rate)) : 0
        switch thermal {
        case .critical: return min(30,peak)
        case .elevated: return min((1...31).contains(effective) ? 30 : 60,peak)
        case .normal: break
        }
        switch preference {
        case .saving: return min(60,peak)
        case .smooth: return peak
        case .automatic:
            if jank { return min(60,peak) }
            if load == .sparse,supports90,(1...90).contains(effective) {
                let multiple = 90 / effective
                if abs(multiple - multiple.rounded()) < 0.02 { return min(90,peak) }
            }
            return peak
        }
    }

    // A notification for the same AVPlayerItem can be delivered after a loop,
    // seek or replay. Only latch an end that is still true at delivery time.
    static func terminal(paused:Bool,position:Double,duration:Double) -> Bool {
        guard paused,position.isFinite,duration.isFinite,duration > 0 else { return false }
        return position >= duration - min(0.2,duration * 0.2)
    }

    // A held preference does not mean the display link should still fire.
    // Repeated empty draws must never extend the original release deadline.
    struct Hold {
        private(set) var rate = 0.0
        private(set) var deadline:Double?
        mutating func update(request:Double,immediate:Bool,now:Double) {
            if immediate || !now.isFinite {
                self = Self()
            } else if request.isFinite && request > 0 {
                rate = request
                deadline = nil
            } else if rate > 0 {
                if let deadline {
                    if now >= deadline { self = Self() }
                } else { deadline = now + 5000 }
            }
        }
    }
}
