// GPL-3.0 · OnboardingScreen and OnboardingSettingsGuidePolicy
import SwiftUI

struct Welcome: View {
    @Environment(\.dismiss) private var close
    @AppStorage("guideVersion") private var version = 0
    @State private var preset = 0
    @State private var page = 0
    private let profiles = [
        ("推荐默认","跟随系统、五个首页频道、优先 1080P 播放。","sparkles"),
        ("流畅优先","减少动画，关闭液态玻璃，优先 720P 播放。","bolt.fill"),
        ("省流量","优先 480P、关闭自动播放和输入联想。","leaf.fill")
    ]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    if page == 0 {
                        HStack {
                            if let mark = UIImage(named:"AppIcon60x60") {
                                Image(uiImage:mark).resizable().frame(width:65,height:65).clipShape(.rect(cornerRadius:16))
                            }
                            VStack(alignment:.leading) {
                                Text("欢迎使用 BiliPai").font(.title2.bold())
                                Text("SwiftUI 移植版").foregroundStyle(.secondary)
                            }
                        }
                        Label("无需登录即可浏览公开内容。登录方式见“我的”，账号会话保存在本机钥匙串。",systemImage:"person.badge.key")
                        Label("首页双指缩放调整列数。点方格浏览分区，长按视频可加入听视频队列。",systemImage:"square.grid.2x2")
                        Label("历史与搜索记录保存在本机。云端进度上报默认关闭，隐私设置中可以开启内容锁。",systemImage:"hand.raised")
                        Label("非官方开源客户端。请遵守平台规则与版权要求，不向他人提供验证码、Cookie 或传输二维码。",systemImage:"info.circle")
                        Link("查看上游项目与开源许可",destination:URL(string:"https://github.com/jay3-yy/BiliPai/tree/" + Pai.revision)!)
                    } else {
                        Text("选择初始设置").font(.title2.bold())
                        ForEach(profiles.indices,id:\.self) { index in
                            let option = profiles[index]
                            Button { preset = index } label: {
                                HStack(spacing:13) {
                                    Image(systemName:option.2).frame(width:26)
                                    VStack(alignment:.leading,spacing:6) {
                                        Text(option.0).bold()
                                        Text(option.1).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName:preset == index ? "checkmark.circle.fill" : "circle")
                                }.padding(14).background(.quaternary,in:.rect(cornerRadius:16))
                            }.buttonStyle(.plain)
                        }
                        Text("应用预设将调整首页频道、画质、自动播放、外观和联想偏好。不更改账号或隐私授权。").foregroundStyle(.secondary).font(.footnote)
                    }
                }.frame(maxWidth:560,alignment:.leading).padding(22)
            }
            .safeAreaInset(edge:.bottom) {
                VStack {
                    Button {
                        if page == 0 { page = 1 }
                        else { apply(); finish() }
                    } label: {
                        Text(page == 0 ? "下一步" : "应用并开始使用").bold().frame(maxWidth:.infinity).padding(.vertical,6)
                    }.buttonStyle(.borderedProminent)
                    Button("保留现有设置，直接进入") { finish() }
                }.padding().background(.bar)
            }
            .toolbar { if page == 1 { ToolbarItem(placement:.cancellationAction) { Button("上一步") { page = 0 } } } }
            .navigationBarTitleDisplayMode(.inline)
        }.interactiveDismissDisabled()
    }
    private func finish() { version = 1; close() }
    private func apply() {
        let settings = UserDefaults.standard
        settings.set(Pai.homeTabs.joined(separator:","),forKey:"channels")
        settings.set(0,forKey:"style")
        settings.set(false,forKey:"glass")
        settings.set(preset == 1,forKey:"reduceMotion")
        settings.set(preset != 2,forKey:"autoplay")
        if preset == 2 { settings.set(false,forKey:"searchHints") }
        settings.set([80,64,32][preset],forKey:"quality")
    }
}
