// GPL-3.0 · VideoCastPolicy, DlnaCastPlugin. Keep AirPlay on the system picker.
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

private struct ProjectionControls:View {
    let engine:Transport
    let revision:UUID
    @State private var drag:ProjectionRemote.Drag?
    @State private var preview:Double?
    @Environment(\.scenePhase) private var phase

    private func send(_ command:PlayerRemoteCommand) {
        guard phase == .active else { return }
        engine.controlProjection(command,revision:revision)
    }
    private func position(_ range:ClosedRange<Double>) -> Double {
        let value = preview ?? engine.clock
        return value.isFinite ? max(range.lowerBound,min(range.upperBound,value)) : range.lowerBound
    }
    private func timeline(_ range:ClosedRange<Double>) -> some View {
        VStack(spacing:4) {
            Slider(value:Binding(get:{ position(range) },set:{ value in
                if drag != nil { preview = value }
                else if engine.projectionSeekWindow?.contains(value) == true {
                    send(.seek(value)) // VoiceOver and keyboard adjustments
                }
            }),in:range,onEditingChanged:{ active in
                if active {
                    drag = ProjectionRemote.Drag(seek:engine.seekRevision,range:range)
                    preview = nil
                } else {
                    defer { drag = nil; preview = nil }
                    guard let value = preview,let drag,
                          drag.accepts(value,current:engine.projectionSeekWindow,seek:engine.seekRevision) else { return }
                    send(.seek(value))
                }
            })
            .accessibilityLabel("投屏进度")
            .accessibilityValue(Text(Format.clock(Int(position(range)))))
            .accessibilityIdentifier("cast-seek")
            HStack {
                Text(Format.clock(Int(position(range))))
                Spacer()
                Text(Format.clock(Int(range.upperBound)))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    var body:some View {
        let pause = engine.toggleWillPause
        let range = engine.projectionSeekWindow
        Section {
            VStack(spacing:6) {
                if let range { timeline(range) }
                HStack {
                    if range != nil {
                        Button { send(.skip(-15)) } label: {
                            Label("快退 15 秒",systemImage:"gobackward.15").frame(minWidth:44,minHeight:44)
                        }
                    }
                    Spacer()
                    Button { send(.toggle) } label: {
                        Label(pause ? "暂停投屏播放" : "继续投屏播放",systemImage:pause ? "pause.fill" : "play.fill")
                            .frame(minWidth:48,minHeight:48)
                    }.accessibilityIdentifier("cast-play-pause")
                    Spacer()
                    if range != nil {
                        Button { send(.skip(15)) } label: {
                            Label("快进 15 秒",systemImage:"goforward.15").frame(minWidth:44,minHeight:44)
                        }
                    }
                }.buttonStyle(.borderless).labelStyle(.iconOnly).font(.title2)
            }
        } header: {
            Label(engine.buffering ? "外部播放 · 缓冲中" : pause ? "外部播放中" : "外部播放 · 已暂停",
                  systemImage:"airplayvideo")
        }
        .onChange(of:range == nil) { if range == nil { drag = nil; preview = nil } }
        .onChange(of:phase) { if phase != .active { drag = nil; preview = nil } }
    }
}

struct ProjectionPanel:View {
    let engine:Transport
    @Environment(\.dismiss) private var close
    @State private var busy = false
    @State private var failure:String?
    @State private var attempt = 0
    @State private var sendingDLNA = false
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(engine.label).font(.headline).lineLimit(2)
                    if let code = engine.projectionQuality {
                        Text(Pai.quality[code] ?? "投屏专用线路").foregroundStyle(.secondary)
                    }
                }
                if let revision = engine.projectionControlID {
                    ProjectionControls(engine:engine,revision:revision).id(revision)
                }
                if !engine.live && !engine.offline {
                    PlayerDLNAPanel(engine:engine,pending:$sendingDLNA,otherBusy:busy)
                }
                if !engine.ready {
                    Text("请等视频准备好后再试。")
                } else if engine.dlna.active || engine.dlna.busy || sendingDLNA {
                    Text("请结束 DLNA 投屏或断开控制后再选择 AirPlay。").font(.footnote)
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
            .toolbar { Button("完成") { close() }.disabled(sendingDLNA || engine.dlna.busy) }
            .interactiveDismissDisabled(sendingDLNA || engine.dlna.busy)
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
