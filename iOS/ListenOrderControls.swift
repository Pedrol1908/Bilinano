// GPL-3.0 · MusicPlayerContent.MusicSecondaryControls and MusicPlayerVisualPolicy.
import SwiftUI

struct ListenOrderControls:View {
    @Environment(Library.self) private var library
    var body:some View {
        let order = library.listenOrder
        let visit = library.listenVisit
        HStack(spacing:26) {
            Button {
                library.changeListenOrder(shuffle:true,visit:visit)
            } label: {
                Label("随机播放",systemImage:"shuffle")
                    .foregroundStyle(order.shuffled ? Color.accentColor : Color.secondary)
            }
            .accessibilityValue(order.shuffled ? "已开启" : "已关闭")
            .accessibilityIdentifier("listen-shuffle")
            Button {
                library.changeListenOrder(shuffle:false,visit:visit)
            } label: {
                Label(order.mode.label,systemImage:order.mode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(order.mode == .sequential ? Color.secondary : Color.accentColor)
            }
            .accessibilityHint("切换到\(order.mode.next.label)")
            .accessibilityIdentifier("listen-repeat")
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .frame(minHeight:44)
        .disabled(library.listeningNearby && !library.nearbyListenConfirmed)
    }
}
