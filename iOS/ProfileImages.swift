// GPL-3.0 · ProfileAvatarExpansion and SpaceBannerPullConnection
import SwiftUI

struct ProfileImages: View {
    let images:[String]
    var avatar = false
    var size:CGFloat = 68
    @State private var selected = 0
    @State private var viewer:Int?
    @GestureState private var offset:CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var limit:CGFloat { avatar ? size * 2.4 : 150 }
    private var threshold:CGFloat { limit * (avatar ? 0.55 : 0.62) }
    private var zoom:CGFloat { reduce ? 1 : 1 + min(max(offset/limit,0),1) * (avatar ? 0.6 : 0.15) }

    @ViewBuilder var body: some View {
        if images.isEmpty || images[0].secureURL == nil {
            if avatar { Cover("",symbol:"person.fill").frame(width:size,height:size).clipShape(Circle()) }
        } else {
            Group {
                if avatar {
                    Cover(images[0],symbol:"person.fill").frame(width:size,height:size).clipShape(Circle())
                } else {
                    TabView(selection:$selected) {
                        ForEach(images.indices,id:\.self) { i in Cover(images[i],symbol:"photo").tag(i) }
                    }.tabViewStyle(.page(indexDisplayMode:images.count > 1 ? .automatic : .never))
                        .frame(height:165).clipShape(.rect(cornerRadius:15))
                }
            }.scaleEffect(zoom,anchor:.top).opacity(viewer == nil ? 1 : 0)
                .contentShape(Rectangle()).onTapGesture { open() }
                .simultaneousGesture(DragGesture(minimumDistance:12).updating($offset) { value,state,_ in
                    if value.translation.height > abs(value.translation.width) { state = value.translation.height }
                }.onEnded { value in
                    if value.translation.height >= threshold && value.translation.height > abs(value.translation.width) { open() }
                })
                .sensoryFeedback(.impact(weight:.light),trigger:offset >= threshold) { _,now in now }
                .accessibilityElement().accessibilityLabel(avatar ? "查看头像" : "查看空间头图")
                .accessibilityAddTraits(.isButton).accessibilityAction { open() }
                .fullScreenCover(isPresented:Binding(get:{ viewer != nil },set:{ if !$0 { viewer = nil } })) {
                    ZStack(alignment:.topTrailing) {
                        Color.black.ignoresSafeArea()
                        TabView(selection:Binding(get:{ viewer ?? 0 },set:{ viewer = $0 })) {
                            ForEach(images.indices,id:\.self) { i in
                                AsyncImage(url:images[i].secureURL) { phase in
                                    switch phase {
                                    case .success(let image): image.resizable().scaledToFit()
                                    case .failure: ContentUnavailableView("图片加载失败",systemImage:"photo")
                                    default: ProgressView()
                                    }
                                }.tag(i)
                            }
                        }.tabViewStyle(.page(indexDisplayMode:images.count > 1 ? .automatic : .never))
                        Button { selected = viewer ?? selected; viewer = nil } label: {
                            Image(systemName:"xmark.circle.fill").font(.title).padding()
                        }.accessibilityLabel("关闭预览")
                    }.foregroundStyle(.white)
                }
        }
    }
    private func open() {
        guard !images.isEmpty else { return }
        viewer = images.indices.contains(selected) ? selected : 0
    }
}
