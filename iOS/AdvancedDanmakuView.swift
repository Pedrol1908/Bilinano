// GPL-3.0 · AdvancedDanmakuOverlay.kt
import SwiftUI
import CoreText
import UIKit


extension DanmakuTypeface {
    static func weight(_ value:Int) -> Font.Weight {
        switch level(value) {
        case 1: return .ultraLight
        case 2: return .thin
        case 3: return .light
        case 4: return .regular
        case 5: return .medium
        case 6: return .semibold
        case 7: return .bold
        case 8: return .heavy
        default: return .black
        }
    }
    static func font(size:CGFloat,level:Int,family:Family = .sans) -> Font {
        let stroke = weight(level)
        switch family {
        case .sans: return .system(size:size,weight:stroke)
        case .serif: return .system(size:size,weight:stroke,design:.serif)
        case .monospaced: return .system(size:size,weight:stroke,design:.monospaced)
        case .condensed: return Font.system(size:size,weight:stroke).width(.condensed)
        }
    }
}

// BasScenePainter.Node. Keep only a bounded set of immutable local layouts
// per canvas. Movement, seek, fade and animated color do not reshape text.
private final class BasCaptionLayouts {
    private let entries = NSCache<NSString,Layout>()
    private let measurements = NSCache<NSString,NSValue>()
    init() {
        entries.countLimit = 96
        entries.totalCostLimit = 2*1024*1024
        measurements.countLimit = 96
        measurements.totalCostLimit = 512*1024
    }
    // AdvancedDanmakuOverlay.RenderSingleAdvancedDanmaku moves an already
    // sized layer. Reuse only the local dimensions, never an old canvas,
    // color, alpha or position. A viewport or type change forces reflow.
    func mode7(_ text:GraphicsContext.ResolvedText,content:String,size:CGFloat,level:Int,
               viewport:CGSize,environment:EnvironmentValues) -> CGSize {
        let key = ("\(Double(viewport.width).bitPattern)/\(Double(viewport.height).bitPattern)/" +
                   "\(Double(size).bitPattern)/\(level)/\(environment.displayScale)/" +
                   "\(environment.layoutDirection)/\(environment.dynamicTypeSize)/" +
                   "\(environment.legibilityWeight == .bold)/\(environment.locale.identifier)/\(content)") as NSString
        if let value = measurements.object(forKey:key) { return value.cgSizeValue }
        let result = text.measure(in:viewport)
        if result.width.isFinite,result.height.isFinite,result.width > 0,result.height > 0 {
            measurements.setObject(NSValue(cgSize:result),forKey:key,cost:128 + key.length*2)
        }
        return result
    }
    func layout(scene:UUID,index:Int,element:BasScene.Element,text:String,size:CGFloat,level:Int) -> Layout {
        let key = "\(scene.uuidString)/\(index)/\(level)/\(Double(size).bitPattern)/\(text)" as NSString
        if let hit = entries.object(forKey:key) { return hit }
        let weights:[UIFont.Weight] = [.ultraLight,.thin,.light,.regular,.medium,.semibold,.bold,.heavy,.black]
        let weight = weights[DanmakuTypeface.level(level)-1]
        let font:UIFont
        switch element.typeFamily {
        case .sans:font = .systemFont(ofSize:size,weight:weight)
        case .monospaced:font = .monospacedSystemFont(ofSize:size,weight:weight)
        case .condensed:font = .systemFont(ofSize:size,weight:weight,width:.condensed)
        case .serif:
            let system = UIFont.systemFont(ofSize:size,weight:weight)
            font = system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor:$0,size:size) } ?? system
        }
        let result = Layout(style:.init(element,text:text),font:font)
        let cost = (1024*result.rows.count + 80*text.utf16.count) * (result.style.stroke > 0 ? 2 : 1)
        entries.setObject(result,forKey:key,cost:cost)
        return result
    }
    final class Layout {
        struct Row {
            let face:CTLine
            let edge:CTLine?
            let baseline:CGFloat
        }
        let style:BasScene.Caption
        let rows:[Row]
        let measured:CGSize
        private static func color(_ value:Int) -> CGColor {
            CGColor(red:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,
                    blue:CGFloat(value&255)/255,alpha:1)
        }
        init(style:BasScene.Caption,font:UIFont) {
            self.style = style
            let face:[NSAttributedString.Key:Any] = [.font:font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true]
            // Core Text's positive stroke width describes an outline only,
            // expressed as a percentage of the font point size.
            let edge:[NSAttributedString.Key:Any] = [.font:font,
                NSAttributedString.Key(kCTStrokeWidthAttributeName as String):100*style.stroke/font.pointSize,
                NSAttributedString.Key(kCTStrokeColorAttributeName as String):Self.color(style.outline)]
            var rows = [Row]()
            var width:CGFloat = 1,height:CGFloat = 0
            for text in style.lines {
                func line(_ attributes:[NSAttributedString.Key:Any]) -> CTLine {
                    CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:attributes) as CFAttributedString)
                }
                let fill = line(face)
                var ascent:CGFloat = 0,descent:CGFloat = 0,leading:CGFloat = 0
                let advance = CTLineGetTypographicBounds(fill,&ascent,&descent,&leading)
                width = max(width,CGFloat(advance))
                let top = max(ascent,font.ascender)
                rows.append(Row(face:fill,edge:style.stroke > 0 ? line(edge) : nil,baseline:height+top))
                height += max(font.lineHeight,top + max(descent,-font.descender) + max(0,leading))
            }
            self.rows = rows
            measured = DanmakuTypeface.layout(CGSize(width:width,height:height))
        }
        func paint(_ context:GraphicsContext,fill:Int) {
            var layer = context
            layer.withCGContext { cg in
                cg.saveGState()
                defer { cg.restoreGState() }
                cg.scaleBy(x:1,y:-1)
                cg.textMatrix = .identity
                cg.setLineJoin(.round)
                for row in rows {
                    if let edge = row.edge {
                        cg.textPosition = CGPoint(x:0,y:-row.baseline)
                        CTLineDraw(edge,cg)
                    }
                }
                cg.setFillColor(Self.color(fill))
                if style.shadow {
                    cg.setShadow(offset:CGSize(width:1,height:1),blur:2,color:Self.color(0))
                }
                for row in rows {
                    cg.textPosition = CGPoint(x:0,y:-row.baseline)
                    CTLineDraw(row.face,cg)
                }
            }
        }
    }
}

// BasScenePainter. The caller supplies the letterboxed viewport, unshifted
// media time, global opacity, and the same thermal sampling as mode 7.
private extension BasScene {
    func draw(_ index:Int,ms:Int,in context:GraphicsContext,container:CGSize,stage:CGRect,
              fontScale:Double,typeWeight:Int,tint:Int?,budget:inout Int,visits:inout Int,
              start:Double,buttons:inout [BulletHitMap.Button],captions:BasCaptionLayouts,
              world:Double = 1,parent:World = World()) {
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
        let size = CGFloat(min(256,max(0.01,frame.font * fontScale)))
        if node.button {
            guard budget >= 2 else { return }
            let font = DanmakuTypeface.font(size:size,level:node.typeLevel(typeWeight),family:node.typeFamily)
            let rgba = Color(pai:tint ?? Int(node.number("textColor")))
            let text = Text(verbatim:frame.text).font(font)
                .foregroundColor(rgba.opacity(min(1,max(0,node.number("textAlpha",1)))))
            let resolved = layer.resolve(text)
            let glyphs = DanmakuTypeface.layout(resolved.measure(in:CGSize(width:4096,height:2048)))
            guard let layout = node.buttonLayout(frame,glyphs:glyphs,stage:stage,tint:tint) else { return }
            budget -= 2
            let box = CGSize(width:glyphs.width+40,height:glyphs.height+20)
            if !layout.visible.isEmpty {
                var button = layer
                button.translateBy(x:layout.rect.minX,y:layout.rect.minY)
                button.scaleBy(x:CGFloat(frame.scale),y:CGFloat(frame.scale))
                let fill = Color(pai:Int(node.number("fillColor",16777215)))
                    .opacity(min(1,max(0,node.number("fillAlpha",1))))
                button.fill(Path(roundedRect:CGRect(origin:.zero,size:box),cornerRadius:3),with:.color(fill))
                button.draw(resolved,in:CGRect(origin:CGPoint(x:20,y:10),size:glyphs))
                buttons.append(.init(scene:hitIdentity,node:index,rect:layout.visible,start:start,
                                     end:start+Double(node.duration)/1000,milliseconds:layout.destination,label:layout.label,link:layout.link))
            }
            return
        }
        layer.opacity *= min(1,frame.alpha)
        let layout = captions.layout(scene:hitIdentity,index:index,element:node,text:frame.text,
                                     size:size,level:node.typeLevel(typeWeight))
        let measured = layout.measured
        var box = measured
        if let width,let height { box = CGSize(width:width,height:height) }
        guard box.width >= 0,box.height >= 0,box.width <= 16384,box.height <= 8192,
              abs(node.number("anchorX")) <= 10,abs(node.number("anchorY")) <= 10 else { return }
        let basis = parent.placing(frame,box:box,anchorX:node.number("anchorX"),anchorY:node.number("anchorY"))
        let rect = CGRect(origin:.zero,size:measured)
        let margin = layout.style.margin
        if let screen = basis.screen(stage:stage,ink:rect.insetBy(dx:-margin,dy:-margin),
                                     displayScale:Double(layer.environment.displayScale)),screen.cost <= budget {
            budget -= screen.cost
            var face = layer
            if let affine = screen.affine {
                face.concatenate(affine)
                layout.paint(face,fill:tint ?? frame.color)
            } else {
                // SwiftUI uses row vectors. Project the complete glyph layer
                // once, never the children, which have independent 3D planes.
                var m = ProjectionTransform(CGAffineTransform.identity)
                m.m11 = CGFloat(screen.u.x); m.m12 = CGFloat(screen.u.y); m.m13 = CGFloat(screen.u.z)
                m.m21 = CGFloat(screen.v.x); m.m22 = CGFloat(screen.v.y); m.m23 = CGFloat(screen.v.z)
                m.m31 = CGFloat(screen.t.x); m.m32 = CGFloat(screen.t.y); m.m33 = CGFloat(screen.t.z)
                face.addFilter(.projectionTransform(m))
                face.drawLayer { layout.paint($0,fill:tint ?? frame.color) }
            }
        }
        // An edge-on parent may have a child facing the viewer. Pass opacity
        // and world axes, without flattening its descendants into the filter.
        for child in node.children {
            draw(child,ms:ms,in:layer,container:box,stage:stage,fontScale:fontScale,
                 typeWeight:typeWeight,tint:tint,budget:&budget,visits:&visits,start:start,buttons:&buttons,
                 captions:captions,world:world * frame.scale,parent:basis)
        }
    }
}

private struct SpecialDanmakuTimesKey:EnvironmentKey {
    static let defaultValue = SpecialDanmakuSchedule.Times()
}
extension EnvironmentValues {
    var specialDanmakuTimes:SpecialDanmakuSchedule.Times {
        get { self[SpecialDanmakuTimesKey.self] }
        set { self[SpecialDanmakuTimesKey.self] = newValue }
    }
}

struct AdvancedBulletCanvas:View,Equatable {
    @Environment(\.specialDanmakuTimes) private var times
    let rows:[Bullet]
    let revision:UUID
    let options:BulletOptions
    let media:Double
    let videoBounds:CGRect
    let hits:BulletHitMap?
    let owner:UUID?
    let issued:UInt64
    let showButtons:Bool
    let scale:Double
    let typeWeight:Int

    private nonisolated static func sameWindow(_ lhs:Self,_ rhs:Self) -> Bool {
        lhs.hits === rhs.hits && lhs.owner == rhs.owner && lhs.showButtons == rhs.showButtons &&
            lhs.revision == rhs.revision && lhs.options == rhs.options && lhs.videoBounds == rhs.videoBounds &&
            lhs.scale == rhs.scale && lhs.typeWeight == rhs.typeWeight
    }
    nonisolated static func == (lhs:Self,rhs:Self) -> Bool {
        sameWindow(lhs,rhs) && lhs.media == rhs.media
    }
    private struct Layer:View,Equatable {
        @State private var captions = BasCaptionLayouts()
        let source:AdvancedBulletCanvas
        let bas:Bool
        let time:Double
        let count:Int
        nonisolated static func == (lhs:Self,rhs:Self) -> Bool {
            lhs.bas == rhs.bas && lhs.time == rhs.time && lhs.count == rhs.count &&
                AdvancedBulletCanvas.sameWindow(lhs.source,rhs.source)
        }
        var body:some View { source.paint(bas:bas,media:time,captions:captions) }
    }
    var body:some View {
        // Use exact counts for equality. The thermal thresholds intentionally
        // cap both layers at 13, which cannot distinguish 14 scenes from 13.
        let frame = SpecialDanmakuSchedule.Paint(rows,media:media,held:times)
        ZStack {
            // VideoPlayerSectionHosts paints mode 7 first. BAS buttons
            // must sit above the text layer that cannot receive clicks.
            if frame.advanced.count > 0 {
                Layer(source:self,bas:false,time:frame.advanced.time,count:frame.advanced.count).equatable()
            }
            // Keep the BAS publisher alive long enough to clear old button
            // targets. Only the BAS canvas may publish the hit-test surface.
            if frame.bas.count > 0 || owner != nil {
                Layer(source:self,bas:true,time:frame.bas.time,count:frame.bas.count).equatable()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func paint(bas:Bool,media:Double,captions:BasCaptionLayouts) -> some View {
        Canvas { context,size in
            guard size.width > 0,size.height > 0 else { return }
            let valid = !videoBounds.isEmpty && !videoBounds.isInfinite &&
                videoBounds.minX.isFinite && videoBounds.minY.isFinite &&
                videoBounds.width.isFinite && videoBounds.height.isFinite
            let bounds = valid ? videoBounds : CGRect(origin:.zero,size:size)
            context.clip(to:Path(bounds))
            if !bas {
                paintAdvanced(in:context,bounds:bounds,media:media,captions:captions)
                return
            }
            var buttons:[BulletHitMap.Button] = []
            var remaining = 48,visits = 192
            for row in rows where row.bas != nil {
                guard remaining > 0,visits > 0 else { break }
                guard let scene = row.bas,let ms = Int(exactly:floor((media-row.start) * 1000 + 0.000001))
                else { continue }
                for root in scene.roots {
                    scene.draw(root,ms:ms,in:context,container:bounds.size,stage:bounds,
                               fontScale:(scale.isFinite ? min(2,max(0.3,scale)) : 1) * row.pluginScale,
                               typeWeight:typeWeight,tint:row.basOverride,budget:&remaining,visits:&visits,
                               start:row.start,buttons:&buttons,captions:captions)
                }
            }
            if let owner {
                hits?.publishButtons(showButtons ? buttons : [],media:media,issued:issued,
                                     revision:revision,size:size,owner:owner)
            }
        }
    }
    private func paintAdvanced(in context:GraphicsContext,bounds:CGRect,media:Double,captions:BasCaptionLayouts) {
        for row in rows {
            guard let spec = row.advanced else { continue }
            let size = AdvancedDanmaku.fontSize(scale:scale,pluginScale:row.pluginScale)
            let font = DanmakuTypeface.font(size:size,level:typeWeight)
            let text = context.resolve(Text(spec.content).font(font).foregroundColor(Color(pai:row.color)))
            let metrics = captions.mode7(text,content:spec.content,size:size,level:typeWeight,
                                         viewport:bounds.size,environment:context.environment)
            guard metrics.width.isFinite,metrics.height.isFinite,metrics.width > 0,metrics.height > 0,
                  let pose = spec.placement(media:media,bounds:bounds,text:metrics),pose.alpha > 0 else { continue }
            var layer = context
            layer.translateBy(x:pose.center.x,y:pose.center.y)
            layer.opacity = pose.alpha
            layer.rotate(by:.degrees(pose.degrees))
            layer.draw(text,in:CGRect(x:-metrics.width/2,y:-metrics.height/2,width:metrics.width,height:metrics.height))
        }
    }
}
