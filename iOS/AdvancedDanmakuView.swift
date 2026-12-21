// GPL-3.0 · AdvancedDanmakuOverlay.kt
import SwiftUI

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
