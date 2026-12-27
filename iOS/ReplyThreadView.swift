// GPL-3.0 · SubReplyThreadRowContent and SubReplyDetailComponents.
// Attach this layer to each reply, never a sheet, video or navigation host.
import SwiftUI

// Search hits and routed replies have their own scroll view. Never send
// their entry jumps to the underlying video, search list or conversation.
struct ReplyThreadViewport {
    let reader:ScrollViewProxy
    let motion:Binding<UInt>
    let leading:Binding<String?>
    let moving:Binding<Bool>
}

struct LocatedReplyScroll<Content:View>:View {
    @State private var motion:UInt = 0
    @State private var leading:String?
    @State private var moving = false
    @ViewBuilder let content:(ReplyThreadViewport) -> Content
    var body:some View {
        ScrollViewReader { reader in
            ScrollView {
                content(ReplyThreadViewport(reader:reader,motion:$motion,leading:$leading,moving:$moving))
            }
            .scrollPosition(id:$leading,anchor:.top)
            .modifier(ReplyPagingHost())
            .onScrollPhaseChange { _,phase in
                if phase == .interacting { motion &+= 1 }
                moving = phase == .interacting || phase == .decelerating || phase == .animating
            }
        }
    }
}

struct ReplyRowFocus:ViewModifier,Animatable {
    let index:Int
    let tree:Bool
    let exiting:Bool
    let blur:Bool
    let scale:Double
    var animatableData:Double
    func body(content:Content) -> some View {
        let pose = ReplyThreadPolicy.phase(animatableData,index:index,tree:tree,exiting:exiting,blur:blur,scale:scale)
        return content
            .blur(radius:CGFloat(pose.blur))
            .opacity(pose.opacity)
            .offset(x:CGFloat(pose.x),y:CGFloat(pose.y))
            .transaction { $0.animation = nil }
    }
}

struct ReplyThreadBranch<Content:View>:View {
    let row:ReplyThreadPolicy.Row
    let limit:Int
    let collapsed:Bool
    let toggle:() -> Void
    @ViewBuilder let content:() -> Content
    @Environment(\.layoutDirection) private var direction
    private var inset:CGFloat { 24*CGFloat(min(row.depth,limit)) }
    private var connectors:some View {
        let rtl = direction == .rightToLeft
        return Canvas { context,size in
            guard row.depth > 0 else { return }
            let level = min(row.depth,limit)
            let middle:CGFloat = 26 // 8 points of row spacing + the 18 point avatar radius
            func mirror(_ x:CGFloat) -> CGFloat { rtl ? size.width-x : x }
            func rail(_ i:Int) -> CGFloat { mirror(18+24*CGFloat(i)) }
            var path = Path()
            func line(_ i:Int,_ first:CGFloat,_ last:CGFloat) {
                guard first < last else { return }
                path.move(to:CGPoint(x:rail(i),y:first))
                path.addLine(to:CGPoint(x:rail(i),y:last))
            }
            for i in 0..<limit {
                if row.continues(i) || (row.next && row.depth <= limit && i == level-1) {
                    line(i,0,size.height)
                }
            }
            if !row.detached,row.depth <= limit {
                let x = rail(level-1),end = mirror(24*CGFloat(level)-2)
                let bend = middle-9
                if !row.next { line(level-1,0,bend) }
                path.move(to:CGPoint(x:x,y:bend))
                path.addCurve(to:CGPoint(x:end,y:middle),control1:CGPoint(x:x,y:middle),
                              control2:CGPoint(x:end,y:middle))
            }
            if row.depth > limit { line(level,0,middle-20) }
            if (row.descendants > 0 && !collapsed) || row.deepContinuation(limit) {
                line(level,middle+20,size.height)
            }
            context.stroke(path,with:.color(Color.secondary.opacity(0.38)),
                           style:StrokeStyle(lineWidth:1.5,lineCap:.round))
        }
        .padding(.vertical,-8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            content()
            if row.descendants > 0 {
                Button(action:toggle) {
                    HStack(spacing:5) {
                        Text(collapsed ? "展开 \(row.descendants) 条回复" : "收起分支")
                        Image(systemName:collapsed ? "chevron.down" : "chevron.up")
                    }
                    .font(.footnote.weight(.medium))
                    .frame(minWidth:48,minHeight:48)
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("subreply-branch-"+row.id)
                .padding(.leading,46)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.leading,inset)
        .background { if row.depth > 0 { connectors } }
    }
}
