// GPL-3.0 · VideoDetailLandscapeCommentPanelHost and LandscapeCommentPanel.
import SwiftUI

struct LandscapeComments:View {
    let engine:Transport
    let page:VideoCommentPage
    let mediaKey:String
    let count:Int?
    @Binding var left:Bool
    let close:() -> Void
    let back:(() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @GestureState private var drag = CGSize.zero
    private var animation:Animation? { reduce || steady ? nil : .easeOut(duration:0.18) }
    private func dismissGesture(_ width:Double) -> some Gesture {
        DragGesture(minimumDistance:14,coordinateSpace:.global)
            .updating($drag) { value,state,_ in state = value.translation }
            .onEnded { value in
                if LandscapeCommentPolicy.dismiss(left:left,width:width,
                    x:value.translation.width,y:value.translation.height,vx:value.velocity.width) {
                    close()
                }
            }
    }
    private var header:some View {
        HStack(spacing:6) {
            if let back {
                Button(action:back) { Image(systemName:"chevron.left").frame(width:38,height:44) }
                    .accessibilityLabel("横屏返回上一页")
                    .accessibilityIdentifier("pai-comments-back")
                    .keyboardShortcut(.escape,modifiers:[])
            } else {
                Image(systemName:"text.bubble.fill").foregroundStyle(.tint).accessibilityHidden(true)
            }
            Text(count.map { "评论 " + Format.count($0) } ?? "视频评论")
                .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength:0)
            Button { withAnimation(animation) { left.toggle() } } label: {
                Image(systemName:left ? "rectangle.righthalf.inset.filled" : "rectangle.lefthalf.inset.filled")
                    .frame(width:44,height:44)
            }.accessibilityLabel(left ? "移到右侧" : "移到左侧")
                .accessibilityIdentifier("pai-comments-side")
            let dismiss = Button(action:close) {
                Image(systemName:"xmark.circle.fill").font(.title3).frame(width:44,height:44)
            }.accessibilityLabel("关闭评论").accessibilityIdentifier("pai-comments-close")
            if back == nil { dismiss.keyboardShortcut(.escape,modifiers:[]) } else { dismiss }
        }.padding(.leading,14).padding(.trailing,4).frame(minHeight:48)
    }
    var body:some View {
        GeometryReader { host in
            let width = LandscapeCommentPolicy.width(host.size.width)
            let distance = LandscapeCommentPolicy.displacement(left:left,width:width,x:drag.width,y:drag.height)
            ZStack(alignment:left ? .leading : .trailing) {
                Color.black.opacity(0.18).ignoresSafeArea().onTapGesture(perform:close)
                    .accessibilityHidden(true)
                VStack(spacing:0) {
                    header
                    Divider()
                    ScrollView {
                        Discussion(subject:page.subject,seek:engine.seek,initial:page,
                                   duration:Int(engine.duration),panel:true,commentCreator:engine.source?.mid ?? 0)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .modifier(DiscussionPosition(memory:page,section:1,mediaKey:mediaKey,wide:true))
                }
                .frame(width:width,height:host.size.height)
                .background(.regularMaterial)
                .background(Color.canvas.opacity(0.94))
                .clipShape(.rect(cornerRadius:18))
                .contentShape(.rect)
                .background(CaptionRegionProbe(left ? .leading : .trailing))
                .offset(x:left ? -distance : distance)
                .animation(animation,value:drag == .zero)
                .simultaneousGesture(dismissGesture(width))
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { (back ?? close)() }
            }
        }
    }
}
