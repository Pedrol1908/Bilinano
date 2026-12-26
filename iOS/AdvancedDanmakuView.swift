// GPL-3.0 · AdvancedDanmakuOverlay.kt
import SwiftUI


// BasScenePainter. The caller supplies the letterboxed viewport, unshifted
// media time, global opacity, and the same thermal sampling as mode 7.
private extension BasScene {
    func draw(_ index:Int,ms:Int,in context:GraphicsContext,container:CGSize,stage:CGRect,
              fontScale:Double,tint:Int?,budget:inout Int,visits:inout Int,world:Double = 1,parent:World = World()) {
        guard budget > 0,visits > 0 else { return }
        visits -= 1
        let node = elements[index]
        guard let frame = node.frame(ms,width:Double(container.width),height:Double(container.height),stage:Double(stage.width)),
              frame.alpha > 0,abs(frame.scale) > 0.0001,abs(frame.scale * world) <= 16,
              abs(frame.x) < 100000,abs(frame.y) < 100000 else { return }
        var layer = context
        func length(_ name:String,_ span:CGFloat) -> CGFloat? {
            guard let value = node.attributes[name] else { return nil }
            return CGFloat(value.resolve(Double(span)))
        }
        let width = length("width",container.width),height = length("height",container.height)
        if let shape = node.vector {
            // Paths are roots. Their fixed scale and authored viewBox remain affine.
            layer.translateBy(x:stage.minX+CGFloat(frame.x),y:stage.minY+CGFloat(frame.y))
            layer.scaleBy(x:CGFloat(frame.scale),y:CGFloat(frame.scale))
            let paint = VectorPaint(node,tint:tint,opacity:frame.alpha)
            let cost = shape.cost(fill:paint.fillAlpha > 0,stroke:paint.drawsBorder)
            guard cost > 0,cost <= budget,let layout = shape.layout(width:width,height:height) else { return }
            budget -= cost
            if layout.clip {
                layer.clip(to:Path(CGRect(origin:.zero,size:layout.size)))
                layer.translateBy(x:layout.offset.x,y:layout.offset.y)
                layer.scaleBy(x:layout.factor,y:layout.factor)
            }
            let path = Path(shape.path)
            if paint.fillAlpha > 0 {
                layer.fill(path,with:.color(Color(pai:paint.fill).opacity(paint.fillAlpha)))
            }
            if paint.drawsBorder,paint.width*layout.factor*CGFloat(abs(frame.scale*world)) <= 4096 {
                let style = StrokeStyle(lineWidth:paint.width,lineCap:.butt,lineJoin:.miter,miterLimit:4)
                layer.stroke(path,with:.color(Color(pai:paint.border).opacity(paint.borderAlpha)),style:style)
            }
            return
        }
        layer.opacity *= min(1,frame.alpha)
        let size = min(256,max(0.01,frame.font * fontScale))
        let font = Font.system(size:CGFloat(size),weight:node.number("bold",1) != 0 ? .bold : .medium)
        let text = Text(verbatim:frame.text).font(font)
        let resolved = layer.resolve(text.foregroundColor(Color(pai:tint ?? frame.color)))
        let measured = resolved.measure(in:CGSize(width:16384,height:8192))
        var box = measured
        if let width,let height { box = CGSize(width:width,height:height) }
        guard box.width >= 0,box.height >= 0,box.width <= 16384,box.height <= 8192,
              abs(node.number("anchorX")) <= 10,abs(node.number("anchorY")) <= 10 else { return }
        let basis = parent.placing(frame,box:box,anchorX:node.number("anchorX"),anchorY:node.number("anchorY"))
        let rect = CGRect(origin:.zero,size:measured)
        func paint(_ context:GraphicsContext) {
            var ink = context
            if node.number("textShadow",1) != 0 {
                let shadow = ink.resolve(text.foregroundColor(Color.black.opacity(0.7)))
                ink.draw(shadow,in:rect.offsetBy(dx:1,dy:1))
            }
            let stroke = CGFloat(min(12,node.number("strokeWidth"))) / 2
            if stroke > 0 {
                let edge = ink.resolve(text.foregroundColor(Color(pai:Int(node.number("strokeColor",16777215)))))
                for d in [stroke,-stroke] {
                    ink.draw(edge,in:rect.offsetBy(dx:d,dy:0))
                    ink.draw(edge,in:rect.offsetBy(dx:0,dy:d))
                }
            }
            ink.draw(resolved,in:rect)
        }
        if let screen = basis.screen(stage:stage,ink:rect.insetBy(dx:-7,dy:-7),
                                     displayScale:Double(layer.environment.displayScale)),screen.cost <= budget {
            budget -= screen.cost
            var face = layer
            if let affine = screen.affine {
                face.concatenate(affine)
                paint(face)
            } else {
                // SwiftUI uses row vectors. Project the complete glyph layer
                // once, never the children, which have independent 3D planes.
                var m = ProjectionTransform(CGAffineTransform.identity)
                m.m11 = CGFloat(screen.u.x); m.m12 = CGFloat(screen.u.y); m.m13 = CGFloat(screen.u.z)
                m.m21 = CGFloat(screen.v.x); m.m22 = CGFloat(screen.v.y); m.m23 = CGFloat(screen.v.z)
                m.m31 = CGFloat(screen.t.x); m.m32 = CGFloat(screen.t.y); m.m33 = CGFloat(screen.t.z)
                face.addFilter(.projectionTransform(m))
                face.drawLayer { paint($0) }
            }
        }
        // An edge-on parent may have a child facing the viewer. Pass opacity
        // and world axes, without flattening its descendants into the filter.
        for child in node.children {
            draw(child,ms:ms,in:layer,container:box,stage:stage,fontScale:fontScale,
                 tint:tint,budget:&budget,visits:&visits,world:world * frame.scale,parent:basis)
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
                for root in scene.roots {
                    scene.draw(root,ms:ms,in:context,container:bounds.size,stage:bounds,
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
