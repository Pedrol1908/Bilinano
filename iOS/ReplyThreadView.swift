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
    let position:Binding<ScrollPosition>
    let frames:ReplyThreadFrames
}

// This cache is deliberately not observable. Scrolling changes coordinates
// continuously, but the page reader only samples them at a transaction edge.
@MainActor final class ReplyThreadFrames {
    enum Space:Hashable { case list }
    var scroll = 0.0
    var visible:[String:ReplyThreadPolicy.PageAnchor.Frame] = [:]
}
struct ReplyFramePreference:PreferenceKey {
    static let defaultValue:[String:ReplyThreadPolicy.PageAnchor.Frame] = [:]
    static func reduce(value:inout [String:ReplyThreadPolicy.PageAnchor.Frame],
                       nextValue:() -> [String:ReplyThreadPolicy.PageAnchor.Frame]) {
        value.merge(nextValue(),uniquingKeysWith:{ _,latest in latest })
    }
}

struct LocatedReplyScroll<Content:View>:View {
    @State private var motion:UInt = 0
    @State private var leading:String?
    @State private var moving = false
    @State private var position = ScrollPosition(idType:String.self)
    @State private var frames = ReplyThreadFrames()
    @ViewBuilder let content:(ReplyThreadViewport) -> Content
    var body:some View {
        ScrollViewReader { reader in
            ScrollView {
                content(ReplyThreadViewport(reader:reader,motion:$motion,leading:$leading,moving:$moving,
                                            position:$position,frames:frames))
                    .coordinateSpace(name:ReplyThreadFrames.Space.list)
            }
            .scrollPosition($position,anchor:.top)
            .onChange(of:position.viewID(type:String.self),initial:true) { _,value in leading = value }
            .onPreferenceChange(ReplyFramePreference.self) { rows in
                Task { @MainActor in frames.visible = rows }
            }
            .onScrollGeometryChange(for:Double.self) { geometry in
                Double(geometry.contentOffset.y+geometry.contentInsets.top)
            } action: { _,value in frames.scroll = value }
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

// A folded keyword row can insert an extra control above the avatar.
// Resolve the connector against the actual avatar in the same layout pass.
struct ReplyAvatarPosition:PreferenceKey {
    static let defaultValue:Anchor<CGRect>? = nil
    static func reduce(value:inout Anchor<CGRect>?,nextValue:() -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct ReplyBranchAction:View {
    let row:ReplyThreadPolicy.Row
    let collapsed:Bool
    let toggle:() -> Void
    var body:some View {
        Button(action:toggle) {
            HStack(spacing:4) {
                Text(collapsed ? "展开 \(row.descendants) 条回复" : "收起分支")
                Image(systemName:collapsed ? "chevron.down" : "chevron.up")
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("subreply-branch-"+row.id)
    }
}

struct ReplyThreadBranch<Content:View>:View {
    let row:ReplyThreadPolicy.Row
    let limit:Int
    let collapsed:Bool
    @ViewBuilder let content:() -> Content
    @Environment(\.layoutDirection) private var direction
    private var inset:CGFloat { 24*CGFloat(min(row.depth,limit)) }
    private func connectors(avatar:CGFloat) -> some View {
        let rtl = direction == .rightToLeft
        return Canvas { context,size in
            let level = min(row.depth,limit)
            let middle = avatar + 8
            func mirror(_ x:CGFloat) -> CGFloat { rtl ? size.width-x : x }
            func rail(_ i:Int) -> CGFloat { mirror(18+24*CGFloat(i)) }
            var path = Path()
            func line(_ i:Int,_ first:CGFloat,_ last:CGFloat) {
                guard first < last else { return }
                path.move(to:CGPoint(x:rail(i),y:first))
                path.addLine(to:CGPoint(x:rail(i),y:last))
            }
            for i in 0..<limit {
                if row.fullRail(i,limit:limit) {
                    line(i,0,size.height)
                }
            }
            if row.elbow(limit) {
                let x = rail(level-1),end = mirror(24*CGFloat(level)-2)
                let bend = middle-9
                if !row.fullRail(level-1,limit:limit) { line(level-1,0,bend) }
                path.move(to:CGPoint(x:x,y:bend))
                path.addCurve(to:CGPoint(x:end,y:middle),control1:CGPoint(x:x,y:middle),
                              control2:CGPoint(x:end,y:middle))
            }
            if row.depth > limit { line(level,0,middle-20) }
            if row.leadsToChild(limit,collapsed:collapsed) {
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
        content()
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.leading,inset)
            .backgroundPreferenceValue(ReplyAvatarPosition.self) { anchor in
                if row.depth > 0 || row.leadsToChild(limit,collapsed:collapsed) {
                    GeometryReader { proxy in
                        connectors(avatar:anchor.map { proxy[$0].midY } ?? 18)
                    }
                }
            }
    }
}
