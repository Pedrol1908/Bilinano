// GPL-3.0 · AdvancedDanmakuOverlay.kt
import SwiftUI


// BasScenePainter. The caller supplies the letterboxed viewport, unshifted
// media time, global opacity, and the same thermal sampling as mode 7.
private extension BasScene {
    func draw(_ index:Int,ms:Int,in context:GraphicsContext,container:CGSize,stage:CGFloat,
              fontScale:Double,tint:Int?,budget:inout Int,visits:inout Int,world:Double = 1) {
        guard budget > 0,visits > 0 else { return }
        visits -= 1
        let node = elements[index]
        guard let frame = node.frame(ms,width:Double(container.width),height:Double(container.height),stage:Double(stage)),
              frame.alpha > 0,abs(frame.scale) > 0.0001,abs(frame.scale * world) <= 16,
              abs(frame.x) < 100000,abs(frame.y) < 100000 else { return }
        var layer = context
        layer.opacity *= min(1,frame.alpha)
        layer.translateBy(x:CGFloat(frame.x),y:CGFloat(frame.y))
        layer.rotate(by:.degrees(frame.degrees))
        layer.scaleBy(x:CGFloat(frame.scale),y:CGFloat(frame.scale))
        func length(_ name:String,_ span:CGFloat) -> CGFloat? {
            guard let value = node.attributes[name] else { return nil }
            return CGFloat(value.resolve(Double(span)))
        }
        let width = length("width",container.width),height = length("height",container.height)
        if let shape = node.vector {
            if let box = shape.box {
                var w = width ?? box.width,h = height ?? box.height
                if width != nil && height == nil { h = w * box.height/box.width }
                if height != nil && width == nil { w = h * box.width/box.height }
                let factor = min(w/box.width,h/box.height)
                guard w > 0,h > 0,w <= 16384,h <= 16384,factor > 0,factor < 4096 else { return }
                layer.clip(to:Path(CGRect(x:0,y:0,width:w,height:h)))
                layer.translateBy(x:(w-box.width*factor)/2-box.minX*factor,
                                  y:(h-box.height*factor)/2-box.minY*factor)
                layer.scaleBy(x:factor,y:factor)
            }
            budget -= 1
            let path = Path(shape.path)
            let fill = Color(pai:tint ?? Int(node.number("fillColor",16777215)))
            layer.fill(path,with:.color(fill.opacity(min(1,max(0,node.number("fillAlpha",1))))))
            let border = node.number("borderWidth")
            if border > 0 {
                let stroke = Color(pai:Int(node.number("borderColor")))
                let alpha = min(1,max(0,node.number("borderAlpha",1)))
                layer.stroke(path,with:.color(stroke.opacity(alpha)),lineWidth:CGFloat(min(64,border)))
            }
            return
        }
        let size = min(256,max(0.01,frame.font * fontScale))
        let font = Font.system(size:CGFloat(size),weight:node.number("bold",1) != 0 ? .bold : .medium)
        let text = Text(verbatim:frame.text).font(font)
        let resolved = layer.resolve(text.foregroundColor(Color(pai:tint ?? frame.color)))
        let measured = resolved.measure(in:CGSize(width:16384,height:8192))
        var box = measured
        if let width,let height { box = CGSize(width:width,height:height) }
        guard box.width >= 0,box.height >= 0,box.width <= 16384,box.height <= 8192,
              abs(node.number("anchorX")) <= 10,abs(node.number("anchorY")) <= 10 else { return }
        budget -= 1
        layer.translateBy(x:-box.width * CGFloat(node.number("anchorX")),y:-box.height * CGFloat(node.number("anchorY")))
        let rect = CGRect(origin:.zero,size:measured)
        if node.number("textShadow",1) != 0 {
            let shadow = layer.resolve(text.foregroundColor(Color.black.opacity(0.7)))
            layer.draw(shadow,in:rect.offsetBy(dx:1,dy:1))
        }
        let stroke = CGFloat(min(12,node.number("strokeWidth"))) / 2
        if stroke > 0 {
            let edge = layer.resolve(text.foregroundColor(Color(pai:Int(node.number("strokeColor",16777215)))))
            for d in [stroke,-stroke] {
                layer.draw(edge,in:rect.offsetBy(dx:d,dy:0))
                layer.draw(edge,in:rect.offsetBy(dx:0,dy:d))
            }
        }
        layer.draw(resolved,in:rect)
        for child in node.children {
            draw(child,ms:ms,in:layer,container:box,stage:stage,fontScale:fontScale,
                 tint:tint,budget:&budget,visits:&visits,world:world * frame.scale)
        }
    }
}

struct AdvancedBulletCanvas:View,Equatable {
    let rows:[Bullet]
    let revision:UUID
    let options:BulletOptions
    let media:Double
    let videoBounds:CGRect
    let scale:Double

    // The same frozen time in the same prepared window has identical rows.
    // Avoid traversing the path arrays or repainting on ordinary-only pulses.
    nonisolated static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.revision == rhs.revision && lhs.options == rhs.options && lhs.media == rhs.media &&
            lhs.videoBounds == rhs.videoBounds && lhs.scale == rhs.scale
    }
    var body:some View {
        Canvas { context,size in
            guard size.width > 0,size.height > 0 else { return }
            let valid = !videoBounds.isEmpty && !videoBounds.isInfinite &&
                videoBounds.minX.isFinite && videoBounds.minY.isFinite &&
                videoBounds.width.isFinite && videoBounds.height.isFinite
            let bounds = valid ? videoBounds : CGRect(origin:.zero,size:size)
            let font = Font.system(size:AdvancedDanmaku.fontSize(scale:scale),weight:.medium)
            context.clip(to:Path(bounds))
            var remaining = 48,visits = 192
            for row in rows where row.bas != nil {
                guard remaining > 0,visits > 0 else { break }
                guard let scene = row.bas,let ms = Int(exactly:floor((media-row.start) * 1000 + 0.000001))
                else { continue }
                var viewport = context
                viewport.translateBy(x:bounds.minX,y:bounds.minY)
                for root in scene.roots {
                    scene.draw(root,ms:ms,in:viewport,container:bounds.size,stage:bounds.width,
                               fontScale:scale.isFinite ? min(2,max(0.3,scale)) : 1,tint:row.basOverride,budget:&remaining,visits:&visits)
                }
            }
            for row in rows {
                guard let spec = row.advanced else { continue }
                let text = context.resolve(Text(spec.content).font(font).foregroundColor(Color(pai:row.color)))
                let metrics = text.measure(in:bounds.size)
                guard let pose = spec.placement(media:media,bounds:bounds,text:metrics) else { continue }
                var layer = context
                layer.translateBy(x:pose.center.x,y:pose.center.y)
                layer.opacity = pose.alpha
                layer.rotate(by:.degrees(pose.degrees))
                layer.draw(text,in:CGRect(x:-metrics.width/2,y:-metrics.height/2,width:metrics.width,height:metrics.height))
            }
        }
    }
}
