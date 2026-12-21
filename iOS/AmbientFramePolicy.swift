// GPL-3.0 · AmbientFramePolicy.kt and PlayerAmbientGlow.kt
import Foundation
import CoreGraphics

enum AmbientFramePolicy {
    static func sampleSize(_ width:Int,_ height:Int) -> (Int,Int) {
        let w = max(1,width),h = max(1,height)
        let scale = 96 / Double(max(w,h))
        return (max(1,Int((Double(w)*scale).rounded())),max(1,Int((Double(h)*scale).rounded())))
    }
    static func intervalMS(saving:Bool,still:Bool) -> Int {
        (saving ? 250 : 125) * (still ? 2 : 1)
    }
    static func opacity(strength:Int,full:Bool,light:Bool) -> Double {
        let value = strength == 0 ? 0.18 : strength == 2 ? 0.42 : 0.30
        return full ? min(0.72,value*1.6) : value * (light ? 0.45 : 1)
    }

    // x and y point out from the image (-1, 0, +1). Masks stay stationary
    // when a fullscreen strip is mirrored about its inner edge.
    struct Edge:Equatable {
        let bounds,source:CGRect
        let x,y:Int
        let mirrorX,mirrorY:Bool
    }
    static func edges(video:CGRect,viewport:CGRect,full:Bool) -> [Edge] {
        guard !viewport.isEmpty,!video.isEmpty,video.intersects(viewport),
              [video.minX,video.maxX,video.minY,video.maxY,
               viewport.minX,viewport.maxX,viewport.minY,viewport.maxY].allSatisfy({ $0.isFinite })
        else { return [] }
        let l = video.minX,r = video.maxX,t = video.minY,b = video.maxY
        let left = full ? max(0,l-viewport.minX)*1.25 : 30
        let right = full ? max(0,viewport.maxX-r)*1.25 : 30
        let top = full ? max(0,t-viewport.minY)*1.25 : 30
        let bottom = full ? max(0,viewport.maxY-b)*1.25 : 0
        let xs = [l-left,l,r,r+right],ys = [t-top,t,b,b+bottom]
        let samples:[CGFloat] = full ? [0,0.16,0.84,1] : [0.10,0.22,0.78,0.90]
        func span(_ direction:Int) -> (CGFloat,CGFloat) {
            if direction == 0 && full { return (0,1) }
            return (samples[direction+1],samples[direction+2]-samples[direction+1])
        }
        var result:[Edge] = []
        for (x,y) in [(0,-1),(0,1),(-1,0),(1,0),(-1,-1),(1,-1),(-1,1),(1,1)] {
            let rect = CGRect(x:xs[x+1],y:ys[y+1],width:xs[x+2]-xs[x+1],height:ys[y+2]-ys[y+1])
            let visible = rect.intersection(viewport)
            guard !visible.isEmpty,visible.width >= 0.5,visible.height >= 0.5 else { continue }
            let u = span(x),v = span(y)
            let source = CGRect(x:u.0,y:v.0,width:u.1,height:v.1)
            result.append(Edge(bounds:rect,source:source,x:x,y:y,mirrorX:full && x != 0,mirrorY:full && y != 0))
        }
        return result
    }
}

// Operates on tightly packed RGBA8 bytes in the same orientation used by
// Core Image. The crop is only for extending colour into the blur kernel.
struct AmbientFrameAnalyzer {
    private var previous:[UInt8] = []
    private var columns = 0
    private var unchangedSince:Int?
    private var lastDetection:Int?
    private var candidate,crop:CGRect?
    private var agreements = 0
    private(set) var transitionMS = 120
    private(set) var still = false

    mutating func analyze(_ rgba:[UInt8],width:Int,height:Int,nowMS:Int) -> CGRect? {
        guard (1...96).contains(width),(1...96).contains(height),rgba.count == width*height*4 else { return nil }
        if columns != width || previous.count != rgba.count {
            self = AmbientFrameAnalyzer()
            columns = width
        } else {
            var difference = 0
            for i in stride(from:0,to:rgba.count,by:4) {
                for j in i..<(i+3) { difference += abs(Int(rgba[j])-Int(previous[j])) }
            }
            let change = Double(difference)/Double(width*height*3*255)
            transitionMS = change >= 0.22 ? 96 : change >= 0.08 ? 140 : 180
            if change < 0.01 {
                let start = unchangedSince ?? nowMS
                unchangedSince = start
                still = nowMS-start >= 3000
            } else {
                unchangedSince = nil
                still = false
            }
        }
        previous = rgba
        let full = CGRect(x:0,y:0,width:width,height:height)
        if let lastDetection,nowMS-lastDetection < 1000 { return crop ?? full }
        lastDetection = nowMS
        func luma(_ x:Int,_ y:Int) -> Int {
            let i = (y*width+x)*4
            return (Int(rgba[i])*54 + Int(rgba[i+1])*183 + Int(rgba[i+2])*19)/256
        }
        var sum = 0,count = 0
        for y in height/4..<max(height/4+1,height*3/4) {
            for x in width/4..<max(width/4+1,width*3/4) {
                sum += luma(x,y)
                count += 1
            }
        }
        // A dark scene neither creates bars nor removes an established crop.
        guard count > 0,sum/count > 24 else {
            agreements = 0
            candidate = nil
            return crop ?? full
        }
        let existing = crop ?? full
        func bars(_ size:Int,_ length:Int,_ keep:CGFloat,_ pixel:(Int,Int)->Int) -> Int {
            for i in 0..<(size/5) {
                let hold = CGFloat(i) < keep
                let limit = hold ? 18 : 12
                var dark = 0
                for j in 0..<length where pixel(i,j) <= limit { dark += 1 }
                if dark*100 < length*(hold ? 92 : 95) { return i }
            }
            return size/5
        }
        let top = bars(height,width,existing.minY) { luma($1,$0) }
        let bottom = bars(height,width,full.maxY-existing.maxY) { luma($1,height-1-$0) }
        let left = bars(width,height,existing.minX) { luma($0,$1) }
        let right = bars(width,height,full.maxX-existing.maxX) { luma(width-1-$0,$1) }
        let next = CGRect(x:left,y:top,width:width-left-right,height:height-top-bottom)
        agreements = candidate == next ? min(3,agreements+1) : 1
        candidate = next
        if agreements == 3 { crop = next }
        return crop ?? full
    }
}
