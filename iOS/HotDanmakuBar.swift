// GPL-3.0 · HotDanmakuBar, VideoPlayerSectionHosts.
// AVKit's content overlay is passive. Paint glyphs and publish the two
// controls to the same coordinate map as the ordinary danmaku canvas.
import SwiftUI

enum HotDanmakuBar {
    typealias Policy = HotDanmakuPolicy
    struct Settings:Sendable {
        let owner:UUID?
        let votes:[String:DanmakuVote]
        let revision:UInt
        let canSend:Bool
        var counts:HotDanmakuCountBoard? = nil
    }
    struct Frame {
        let slot:Double
        let layout:Policy.Layout
        let hits:[Policy.Hit]
        var labels:[Policy.Counter] = []
    }
    private static func title(_ row:Bullet) -> Text {
        Text(verbatim:row.text).font(.system(size:16,weight:.medium)).foregroundColor(.white)
    }
    private static func counter(_ text:String) -> Text {
        Text(verbatim:"×"+text).font(.system(size:19,weight:.bold).italic().monospacedDigit())
            .foregroundColor(.white)
    }
    static func draw(_ settings:Settings?,index:Policy.Index,time:Double,band:BulletChrome.Band,
                     width:Double,line:Double,context:GraphicsContext) -> Frame {
        let slot = Policy.slot(enabled:settings != nil,height:band.height,lineHeight:line)
        let blank = Frame(slot:slot,layout:.init(entries:[]),hits:[])
        guard let settings,slot >= 30,width > 2,time.isFinite,
              let ms = Int(exactly:(max(0,time)*1000).rounded()) else { return blank }
        var canvas = context
        canvas.addFilter(.shadow(color:.black.opacity(0.9),radius:2,x:1,y:1))
        let available = width-2
        let layout = index.layout(ms:ms,width:available,voteRevision:settings.revision) { row in
            let size = CGSize(width:available+1,height:100)
            let measured = canvas.resolve(title(row)).measure(in:size)
            let count = max(Policy.increment(row.likes),Policy.count(row,vote:settings.votes[row.id]))
            let digits = String(repeating:"8",count:String(count).count)
            let metric = canvas.resolve(counter(digits)).measure(in:size)
            return Policy.Width(label:measured.height <= 26 ? ceil(measured.width) : 0,
                                count:ceil((metric.width+2)*1.15))
        }
        guard !layout.entries.isEmpty else { return blank }
        let used = layout.entries.reduce(0.0) { $0 + $1.width.total }
        let gap = max(0,(available-used)/Double(layout.entries.count+1))
        var x = 1+gap
        let y = band.top+slot/2
        var hits:[Policy.Hit] = []
        var labels:[Policy.Counter] = []
        for entry in layout.entries {
            let row = entry.row
            let vote = settings.votes[row.id]
            let liked = vote?.liked == true
            let count = Policy.count(row,vote:vote)
            var left = x+1
            canvas.draw(title(row),at:CGPoint(x:left,y:y),anchor:.leading)
            left += entry.width.label
            if settings.counts != nil {
                labels.append(.init(id:row.id,target:count,left:left,centerY:y,width:entry.width.count))
            } else {
                canvas.draw(counter(String(count)),at:CGPoint(x:left+1,y:y),anchor:.leading)
            }
            left += entry.width.count
            let icon = Image(systemName:liked ? "heart.fill" : "heart")
            var heart = canvas.resolve(icon)
            heart.shading = .color(liked ? Color.accentColor : .white)
            canvas.draw(heart,in:CGRect(x:left+1,y:y-8,width:18,height:16))
            hits.append(Policy.Hit(rect:CGRect(x:left-3,y:y-15,width:25,height:30),row:row,action:.like))
            left += 24
            let button = Path(roundedRect:CGRect(x:left,y:y-12,width:36,height:24),cornerRadius:12)
            canvas.fill(button,with:.color(.white.opacity(0.16)))
            canvas.stroke(button,with:.color(.white.opacity(0.4)),lineWidth:1)
            canvas.draw(Text(verbatim:"+1").font(.system(size:15,weight:.bold))
                .foregroundColor(.white.opacity(settings.canSend ? 1 : 0.45)),at:CGPoint(x:left+18,y:y))
            if settings.canSend {
                hits.append(Policy.Hit(rect:CGRect(x:left-1,y:y-15,width:38,height:30),row:row,action:.repeatText))
            }
            x += entry.width.total+gap
        }
        return Frame(slot:slot,layout:layout,hits:hits,labels:labels)
    }
}
