// GPL-3.0 · LandscapeDanmakuComposer, PlainLandscapeDanmakuComposer and VideoPlayerOverlay.
import SwiftUI

struct LandscapeDanmakuComposer<StylePanel:View>:View {
    @Binding var text:String
    let sending,canSubmit,attention:Bool
    let error:String?
    let cancel,send:() -> Void
    @ViewBuilder let settings:() -> StylePanel
    @State private var style = false
    @FocusState private var focus:Bool

    private var styleButton:some View {
        Button {
            style.toggle()
            focus = !style
        } label: {
            Text("A").underline().font(.title2.bold()).frame(width:44,height:44)
                .foregroundStyle(style ? Color.accentColor : Color.white)
        }
        .accessibilityLabel("弹幕样式")
        .accessibilityIdentifier("danmaku_landscape_style_toggle")
    }
    @ViewBuilder private var clearButton:some View {
        if !text.isEmpty {
            Button { text = ""; style = false; focus = true } label: {
                Image(systemName:"xmark.circle.fill").frame(width:44,height:44)
            }.accessibilityLabel("清空弹幕")
        }
    }
    private func input(narrow:Bool) -> some View {
        VStack(spacing:4) {
            HStack(spacing:4) {
                if !narrow { styleButton }
                TextField("发个友善的弹幕见证当下",text:$text)
                    .focused($focus).submitLabel(.done).onSubmit { focus = false }
                    .onChange(of:focus) { if focus { style = false } }
                    .font(.body).padding(.horizontal,14).frame(minHeight:42)
                    .background(Color.white,in:.capsule).environment(\.colorScheme,.light)
                    .foregroundStyle(Color.black)
                    .accessibilityIdentifier("danmaku_landscape_composer_input")
                if !narrow { clearButton }
                Button(action:send) {
                    Group {
                        if sending { ProgressView().tint(.white) }
                        else if attention { Text("关注按钮").font(.caption.bold()) }
                        else { Image(systemName:"paperplane.fill").font(.title3) }
                    }.frame(minWidth:44,minHeight:44)
                }
                .disabled(!canSubmit).opacity(canSubmit || sending ? 1 : 0.48)
                .accessibilityLabel(attention ? "确认发送关注按钮" : "发送弹幕")
                .accessibilityIdentifier("danmaku_landscape_send")
                Button(action:cancel) { Image(systemName:"xmark").frame(width:44,height:44) }
                    .accessibilityLabel("取消发送")
            }
            if narrow {
                HStack { styleButton; Spacer(); clearButton }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
        }
    }
    var body:some View {
        GeometryReader { geo in
            ZStack(alignment:.bottom) {
                Color.black.opacity(0.28).ignoresSafeArea()
                    .onTapGesture { if !sending { cancel() } }.accessibilityHidden(true)
                VStack(spacing:4) {
                    input(narrow:geo.size.width < 320)
                    if style {
                        ScrollView {
                            VStack(alignment:.leading,spacing:14) { settings() }
                                .pickerStyle(.segmented).padding(.vertical,6)
                        }.frame(maxHeight:max(70,min(244,geo.size.height-120)))
                    }
                }
                .padding(.horizontal,10).padding(.vertical,6)
                .frame(maxWidth:450)
                .foregroundStyle(.white)
                .background(Color(white:0.12),in:.rect(cornerRadius:14))
                .environment(\.colorScheme,.dark)
                .padding(.bottom,4)
                .disabled(sending)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
            .accessibilityAddTraits(.isModal)
        }
        .task { await Task.yield(); if !Task.isCancelled,!style { focus = true } }
        .onDisappear { focus = false }
    }
}

// The measured slot is separate from screen width. Don't let a short,
// wide display turn the input capsule into a vertical sliver.
struct DanmakuControlSlot:View {
    let width:CGFloat
    let logged:Bool
    let perform:() -> Void
    var body:some View {
        GeometryReader { geo in
            let control = DanmakuComposerPolicy.control(width:width,space:geo.size.width)
            if control != .menu {
                Button(action:perform) {
                    HStack(spacing:6) {
                        Image(systemName:"square.and.pencil")
                        if control == .capsule {
                            Text(logged ? "发个友善的弹幕见证当下" : "登录后发送弹幕")
                                .font(.caption).lineLimit(1)
                        }
                    }
                    .padding(.horizontal,10).frame(minHeight:32)
                    .background(.white.opacity(0.16),in:.capsule)
                    .frame(minHeight:44).contentShape(Rectangle())
                }
                .accessibilityLabel(logged ? "发送弹幕" : "登录后发送弹幕")
                .accessibilityIdentifier("danmaku-control-bar-composer")
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.frame(minWidth:0,maxWidth:.infinity,minHeight:44,maxHeight:44).layoutPriority(-1)
    }
}
