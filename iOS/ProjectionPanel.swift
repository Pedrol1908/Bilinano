// GPL-3.0 · VideoCastPolicy. Device discovery and selection belong to AirPlay on iOS.
import SwiftUI
import AVKit

struct SystemRoutePicker:UIViewRepresentable {
    let video:Bool
    func makeUIView(context:Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = video
        picker.activeTintColor = .systemBlue
        picker.accessibilityLabel = video ? "选择 AirPlay 设备" : "选择音频输出"
        return picker
    }
    func updateUIView(_ view:AVRoutePickerView,context:Context) {
        view.prioritizesVideoDevices = video
    }
}

struct ProjectionPanel:View {
    let engine:Transport
    @Environment(\.dismiss) private var close
    @State private var busy = false
    @State private var failure:String?
    @State private var attempt = 0
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(engine.label).font(.headline).lineLimit(2)
                    if let code = engine.projectionQuality {
                        Text(Pai.quality[code] ?? "投屏专用线路").foregroundStyle(.secondary)
                    }
                }
                if !engine.ready {
                    Text("请等视频准备好后再试。")
                } else if !engine.separateSound {
                    Section {
                        HStack {
                            Label("选择设备",systemImage:"airplayvideo")
                            Spacer()
                            SystemRoutePicker(video:true).frame(width:48,height:48)
                        }
                        if engine.usingProjection {
                            Button("恢复原音视频线路") { engine.restoreLocalTracks(); close() }
                        }
                    } footer: {
                        Text("通过右侧系统按钮选择 AirPlay 接收设备。关闭面板后仍可在播放器中控制进度。要断开投屏，请在系统列表中选择本机。字幕和弹幕可能只在本机显示。")
                    }
                } else if engine.canPrepareProjection {
                    Section {
                        if busy { ProgressView("正在检查投屏线路的画面和声音") }
                        else { Button(engine.offline ? "临时合并离线音视频" : "获取投屏线路") { failure = nil; attempt += 1 } }
                        if let failure { Text(failure).foregroundStyle(.secondary) }
                    } footer: {
                        if engine.offline {
                            Text("将音视频在本机临时合成 MP4，需要额外可用存储空间。恢复原线路或结束当前播放时会清理临时文件。请只选择可信设备。")
                        } else {
                            Text("当前视频和音频分开播放。点击后向哔哩哔哩请求可投屏的单文件线路，有 HD 授权时使用当前账号的授权。确认画面和声音后再切换。接收端可能获取播放地址，请只选择可信设备。专用线路播完当前视频后停止。")
                        }
                    }
                } else {
                    Text("互动剧情或 AI 配音暂不支持切换投屏线路。可以使用系统控制中心里的屏幕镜像。")
                }
            }
            .navigationTitle("投屏与 AirPlay").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { close() } }
            .onChange(of:engine.source?.key) { close() }
            .task(id:attempt) {
                guard attempt > 0 else { return }
                busy = true
                defer { busy = false }
                do { try await engine.prepareProjection() }
                catch is CancellationError {}
                catch let issue as Failure { failure = issue.localizedDescription }
                catch { failure = "未能取得投屏线路，请稍后重试" }
            }
        }.presentationDetents([.medium,.large])
    }
}
