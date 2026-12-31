// GPL-3.0 · PiliPlaybackInformationDialog and PlayerAudioBluetoothDialog.
import SwiftUI

struct PlaybackInformation {
    struct Row:Identifiable {
        let id,value:String
    }
    private(set) var rows:[Row] = []
    mutating func add(_ title:String,_ value:String?) {
        guard let value,!value.isEmpty else { return }
        rows.append(Row(id:title,value:value))
    }
    var summary:String {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        return (["BiliPai iOS " + version] + rows.map { $0.id + "  " + $0.value }).joined(separator:"\n")
    }
    // The one-tap error report deliberately excludes all free-form hints,
    // codec strings, route labels, CDN names and URL-derived metadata.
    func failureSummary(steps:[String]) -> String {
        var safe = Self()
        safe.rows = rows.filter { PlaybackRecoveryTrace.reportFields.contains($0.id) }
        return safe.summary + (steps.isEmpty ? "" : "\n播放恢复过程\n" + steps.joined(separator:"\n"))
    }
}

struct PlaybackAudioFocusToggle:View {
    @AppStorage(PlaybackAudioFocus.key) private var focus = true
    var body:some View {
        Toggle(isOn:$focus) {
            Text("播放时暂停其他应用的声音")
            Text(focus ? "开始播放时请求其他音乐或视频应用暂停。" :
                 "允许与其他应用同时发声。电话等系统中断仍会暂停播放。")
        }.accessibilityIdentifier("player-audio-focus")
    }
}

private struct PlayerSoundControls:View {
    let engine:Transport
    @AppStorage(PlaybackSoundPreset.key) private var preset = PlaybackSoundPreset.off.rawValue
    @AppStorage(PlaybackSoundPreset.safeKey) private var safe = true
    @AppStorage(PlayerRouteAudioPolicy.key) private var headphones = false
    @AppStorage(PlaybackSoundPreset.gainKey) private var gain = 1.0
    @AppStorage(StereoPCM.Mode.monoKey) private var mono = false
    @AppStorage(StereoPCM.Mode.normalizeKey) private var normalize = false
    var body:some View {
        let revision = engine.outputRevision
        let current = PlaybackSoundPreset.gain(Float(gain))
        let effect = engine.deviceEffect ?? PlaybackSoundPreset(rawValue:preset) ?? .off
        Section {
            PlaybackAudioFocusToggle()
            Toggle("单耳模式",isOn:$mono).onChange(of:mono) { engine.refreshStereo() }
            Toggle("自动平衡曲目响度",isOn:$normalize).onChange(of:normalize) { engine.refreshStereo() }
            Picker("默认音效预设",selection:$preset) {
                ForEach(PlaybackSoundPreset.allCases,id:\.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }.onChange(of:preset) { engine.refreshStereo() }
            if engine.supportsDeviceEffect {
                Picker("当前设备 · " + engine.routeLabel,selection:Binding<String>(
                    get:{ engine.deviceEffect?.rawValue ?? "global" },
                    set:{ engine.setDeviceEffect(PlaybackSoundPreset(rawValue:$0),revision:revision) })) {
                    Text("跟随默认音效").tag("global")
                    ForEach(PlaybackSoundPreset.allCases,id:\.rawValue) { item in
                        Text(item.title).tag(item.rawValue)
                    }
                }.id(revision)
            }
            Toggle("耳机优先 Hi-Res",isOn:$headphones)
                .onChange(of:headphones) { engine.outputPolicyChanged() }
            if headphones {
                Text("自动音质下，耳机优先尝试可用的无损轨道，切回扬声器时优先普通音轨。手动选择在当前设备上优先。无损可能增加流量，蓝牙传输仍受设备限制。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Stepper(value:Binding(get:{ Double(current) },set:{ value in
                engine.changeAmplification(Float(value),expected:current,revision:revision)
            }),in:1.0...3.0,step:0.05) {
                Text(String(format:"扩音 %.2f×",current)).monospacedDigit()
            }
            .id(revision)
            .disabled(!engine.canAmplify)

            Toggle("切换耳机时还原扩音",isOn:$safe)
                .onChange(of:safe) { if safe { engine.updateProtection() } }
            if current > 1 {
                Button("还原为 1 倍") { engine.changeAmplification(1,expected:current,revision:revision) }
            }
            if (mono || normalize || effect != .off || current > 1 || !engine.canAmplify) && !engine.stereoMessage.isEmpty {
                Text(engine.stereoMessage).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback-stereo-state")
            }
        } header: { Text("音频处理") } footer: {
            Text("先降低耳机音量。扩音和音效会改变响度，长时间高音量可能损伤听力。建议保留耳机保护。")
            Text("单耳模式会混合左右声道。曲目响度平衡和音效预设可以单独设置。仅处理支持的双声道点播音轨，直播、投屏、受保护内容等使用原声。")
        }
        .onDisappear { engine.cancelAmplificationPreview() }
    }
}

// Only numeric data leaves AVFoundation. Never carry URIs, IP addresses,
// session identifiers or raw error messages to the panel or clipboard.
struct PlaybackLogEvent:Sendable {
    let bytes:Int64
    let bitrate:Double
    let requests,stalls,dropped:Int
    var matched:Int = 0
    func append(to info:inout PlaybackInformation,label:String,video:Bool) {
        if bytes >= 0 {
            info.add(label+"已传输",ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
        }
        if bitrate.isFinite,bitrate > 0 {
            info.add(label+"观测速率",String(format:"%.0f kbps",bitrate/1000))
        }
        if requests >= 0 { info.add(label+"请求数",String(requests)) }
        if stalls >= 0 { info.add(label+"卡顿次数",String(stalls)) }
        if video,dropped >= 0 { info.add(label+"掉帧数",String(dropped)) }
    }
}

// 704 VideoPlayerOverlay. Refresh only the mounted control, and discard
// an old pair immediately, even if its final sample is still on the media queue.
struct PlaybackTransferReadout:View {
    let engine:Transport
    let compact:Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false
    @AppStorage(PlaybackBandwidthPolicy.presetKey) private var preset = 0
    @State private var value:PlaybackNetworkSpeedPolicy.Telemetry?
    @State private var owner:UUID?
    @State private var ahead = 0.0
    private var pair:UUID? {
        guard phase == .active,!hidden,!compact || preset != 0 else { return nil }
        return engine.transferPair
    }
    @ViewBuilder private func metrics(_ sample:PlaybackNetworkSpeedPolicy.Telemetry) -> some View {
        if compact {
            if sample.limit > 0 {
                Text(sample.badge(ahead:ahead)).font(.caption2.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.78).foregroundStyle(.white)
                    .padding(.horizontal,9).padding(.vertical,4)
                    .background(.black.opacity(0.56),in:.capsule)
                    .accessibilityIdentifier("playback-bandwidth-badge")
            }
        } else {
            LabeledContent("双轨下载速率",value:sample.speedText)
            PlaybackTrackMetrics(tracks:sample.tracks)
            LabeledContent("当前限速",value:sample.limitText ?? "未限速")
            LabeledContent("已缓冲",value:String(format:"%.1f 秒",ahead))
            if let hit = sample.hitRate { LabeledContent("当前音视频缓存命中率",value:"\(hit)%") }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let pair,pair == owner,let value { metrics(value) }
        }
        .monospacedDigit()
        .task(id:pair) {
            owner = nil
            guard let token = pair else { return }
            while !Task.isCancelled,pair == token {
                let sample = await engine.transferSample(token)
                guard !Task.isCancelled,pair == token else { return }
                let seconds = engine.bufferedTo - engine.clock
                ahead = seconds.isFinite ? max(0,seconds) : 0
                value = sample
                owner = token
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
    }
}

struct PlaybackInformationPanel:View {
    let engine:Transport
    @Environment(\.dismiss) private var close
    @State private var copied = false
    @State private var snapshot = PlaybackInformation()
    @State private var networkEvents = PlaybackInformation()
    @State private var sourceForm:PlaybackSourceEdit.Form?
    @State private var loggedPair:UUID?
    @Environment(\.scenePhase) private var logPhase
    private var logRows:[PlaybackInformation.Row] {
        guard logPhase == .active,let loggedPair,loggedPair == engine.logPair else { return [] }
        return networkEvents.rows
    }
    @AppStorage(PlaybackIssuePolicy.key) private var recordIssues = PlaybackIssuePolicy.defaultEnabled
    @AppStorage("privateMode") private var privateLogs = false
    private var includesEvents:Bool {
        recordIssues && !privateLogs && logPhase == .active && engine.logPair != nil
    }
    private var report:String {
        let rows = logRows
        let recovery = includesEvents ? engine.recoveryEvents : []
        let summary = snapshot.summary + (includesEvents ? engine.playbackIssues.text : "") +
            (recovery.isEmpty ? "" : "\n播放恢复过程\n" + recovery.joined(separator:"\n"))
        guard !rows.isEmpty else { return summary }
        return summary + "\nAVPlayer 最近访问记录\n" +
            rows.map { $0.id + "  " + $0.value }.joined(separator:"\n")
    }
    @AppStorage(BluetoothPlaybackResume.key) private var rewind = true
    @AppStorage(MediaButtonMode.key) private var mediaKeys = MediaButtonMode.queue.rawValue
    var body:some View {
        NavigationStack {
            Form {
                if !engine.cdnOptions.isEmpty {
                    Section {
                        PlaybackCDNMenu(engine:engine)
                        PlaybackCDNDiagnostics(engine:engine)
                    } header: { Text("播放线路") } footer: {
                        Text("仅列出当前分集可用的线路。切换保留进度、倍速和暂停状态，线路失败时仍会自动尝试其他可用地址。")
                    }
                }
                if let owner = engine.sourceEditorOwner {
                    Section {
                        Button {
                            sourceForm = engine.openSourceEditor(owner)
                        } label: { Label("编辑播放地址",systemImage:"link") }
                        .accessibilityIdentifier("edit-playback-sources")
                    } footer: {
                        if engine.usesEditedSource {
                            Text("正在使用临时播放地址。恢复原线路后可投屏、剪辑和切换音轨。")
                        }
                    }
                }
                if engine.codecOptions.count > 1 || engine.canTryMP4 || engine.compatible || engine.checkingMP4 {
                    Section {
                        VideoCodecMenu(engine:engine)
                        if engine.checkingMP4 { ProgressView("正在检查画面与声音") }
                        else if engine.compatible { Button("切回原线路") { engine.returnFromMP4(); close() } }
                        else if engine.canTryMP4 {
                            Button("改用兼容播放 · 公开 MP4") { engine.switchToMP4(); close() }
                        }
                    } header: { Text("画面异常") } footer: {
                        Text("出现黑屏、花屏或偏色时，可尝试其他可用编码或公开 MP4。切换编码会更新首选，兼容播放只在本次生效。")
                    }
                }
                PlayerSoundControls(engine:engine)
                Section {
                    Toggle("蓝牙断开后续播回退",isOn:$rewind)
                        .onChange(of:rewind) { if !rewind { engine.cancelBluetoothResume() } }
                    Picker("上一首与下一首",selection:$mediaKeys) {
                        ForEach(MediaButtonMode.allCases,id:\.rawValue) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                } header: { Text("耳机与锁屏控制") } footer: {
                    Text("蓝牙音频断开时暂停。10 分钟内主动续播同一视频时淡入，已播放至少 3 秒且可跳转时回退 2.5 秒。直播不回退。")
                    Text("智能切换优先切集或切曲。对应方向没有下一项时，改为跳转 15 秒。直播不跳转。iOS 会将耳机和控制中心的上下曲操作交给同一设置。")
                }
                Section {
                    if engine.hasSeparateAudio {
                        let currentOutput = engine.outputRevision
                        Button("立即重新对齐音轨") { engine.calibrate(engine.syncOffset) }
                        BluetoothCalibratorButton(engine:engine)
                        Stepper(value:Binding(get:{ engine.syncOffset },set:{ proposed in
                            if engine.outputRevision == currentOutput { engine.calibrate(proposed) }
                        }),in:-300...300,step:25) {
                            Text(SoundCalibration.label(engine.syncOffset)).monospacedDigit()
                        }
                        Button("恢复默认同步") { engine.calibrate(0) }.disabled(engine.syncOffset == 0)
                    } else {
                        Text("音画校准仅适用于分别加载画面和声音的视频。").foregroundStyle(.secondary)
                    }
                } header: { Text("音画同步") } footer: {
                    if engine.hasSeparateAudio {
                        Text("声音慢时按减号，声音快时按加号，每次调整 25 毫秒。校准值保存在本机。能识别的耳机和 USB 音频设备分别记忆，其他输出沿用同类设置。")
                    }
                }
                Section {
                    ForEach(snapshot.rows) { row in
                        LabeledContent(row.id,value:row.value).monospacedDigit()
                    }
                } header: { Text("播放信息") } footer: {
                    Text("时间差来自两个播放时钟，未包含耳机和扬声器的实际输出延迟。复制的信息不含播放地址、视频名称、设备名称和账号。")
                }
                if !privateLogs,engine.transferPair != nil {
                    Section("当前播放网络") {
                        PlaybackTransferReadout(engine:engine,compact:false)
                        NavigationLink("播放网络与缓存") { PlaybackNetworkSettings() }
                    }
                }
                if !logRows.isEmpty {
                    Section {
                        ForEach(logRows) { row in
                            LabeledContent(row.id,value:row.value).monospacedDigit()
                        }
                    } header: { Text("AVPlayer 最近访问记录") } footer: {
                        Text("按当前轨道的最近一条访问记录统计。观测速率来自媒体传输，切换线路或音轨后数据可能重置。")
                    }
                }
                Section {
                    Toggle("记录播放问题",isOn:$recordIssues)
                        .onChange(of:recordIssues) { if !recordIssues { engine.playbackIssues.clear() } }
                    if includesEvents,!engine.recoveryEvents.isEmpty {
                        DisclosureGroup("播放恢复过程") {
                            ForEach(Array(engine.recoveryEvents.enumerated()),id:\.offset) { _,line in
                                Text(verbatim:line).font(.caption.monospacedDigit())
                            }
                        }
                    }
                    if includesEvents,!engine.playbackIssues.events.isEmpty {
                        DisclosureGroup("最近播放事件") {
                            ForEach(Array(engine.playbackIssues.events.enumerated()),id:\.offset) { _,line in
                                Text(verbatim:line).font(.caption.monospacedDigit())
                            }
                        }
                    }
                    if includesEvents,!engine.playbackIssues.events.isEmpty || !engine.recoveryEvents.isEmpty {
                        Button("清除本次记录") { engine.playbackIssues.clear() }
                    }
                } header: { Text("播放问题") } footer: {
                    Text("本机内存最多保留 40 条播放事件和 32 条恢复步骤，换片时清除。无痕模式下不记录。复制播放信息会附上这些事件。")
                }
                Button(copied ? "已复制播放信息" : "复制播放信息") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                .disabled(snapshot.rows.isEmpty)
            }
            .task(id:logPhase == .active ? engine.logPair : nil) {
                loggedPair = nil
                copied = false
                guard logPhase == .active,let pair = engine.logPair else { return }
                while !Task.isCancelled,engine.logPair == pair {
                    let next = await engine.networkLog(pair)
                    guard !Task.isCancelled,engine.logPair == pair,logPhase == .active else { return }
                    networkEvents = next
                    loggedPair = pair
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                }
            }
            .navigationTitle("播放信息与同步")
            .sheet(item:$sourceForm) { form in PlaybackSourceEditor(engine:engine,form:form) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { close() } }
            .task {
                while !Task.isCancelled {
                    snapshot = engine.information
                    do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
                }
            }
        }.presentationDetents([.medium,.large])
    }
}
