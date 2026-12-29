// GPL-3.0 · PlaybackSettingsScreen, PlaybackBandwidthLimitPreset,
// PlaybackBandwidthLimitScope and PlaybackMediaCacheLimitPreset.
import SwiftUI

struct PlaybackNetworkSettings:View {
    @AppStorage(PlaybackBandwidthPolicy.presetKey) private var preset = 0
    @AppStorage(PlaybackBandwidthPolicy.scopeKey) private var scope = 0
    @AppStorage(PlaybackBandwidthPolicy.capacityKey) private var capacity = 256
    @Environment(\.scenePhase) private var phase
    @State private var sample:PlaybackMediaTransfer.Snapshot?
    @State private var confirming = false
    @State private var clearing = false

    // Use the upstream binary thresholds for both the options and the
    // measured bytes, including values below the first kilobyte.
    private func bytes(_ count:Int) -> String {
        guard count >= 0 else { return "暂不可用" }
        if count < 1024 { return "\(count) B" }
        return ByteCountFormatter.string(fromByteCount:Int64(count),countStyle:.binary)
    }
    private func speed(_ count:Int) -> String {
        count < 0 ? "暂不可用" : bytes(count) + "/s"
    }
    private var bandwidth:some View {
        Section {
            Picker("限制播放网络速率",selection:$preset) {
                Text("不限速").tag(0)
                Text("自适应").tag(-1)
                Text("200 KB/s").tag(200)
                Text("500 KB/s").tag(500)
                Text("1 MB/s").tag(1024)
                Text("2 MB/s").tag(2048)
            }.accessibilityIdentifier("playback-network-preset")
            if preset != 0 {
                Picker("限速生效时机",selection:$scope) {
                    Text("跟随省流量模式").tag(0)
                    Text("仅移动数据").tag(1)
                    Text("始终开启").tag(2)
                }.accessibilityIdentifier("playback-network-scope")
            }
            if let sample {
                LabeledContent("当前限速",value:sample.limit > 0 ? speed(sample.limit) : "未限速")
                    .accessibilityIdentifier("playback-network-limit")
                LabeledContent("实时下载速率",value:speed(sample.speed))
                    .monospacedDigit().accessibilityIdentifier("playback-network-speed")
            } else {
                ProgressView("正在读取播放网络状态")
            }
        } header: {
            Text("播放网络")
        } footer: {
            VStack(alignment:.leading,spacing:5) {
                if preset == -1 { Text("自适应按音视频码率的约 1.35 倍限速。") }
                if preset != 0 && scope == 0 {
                    Text("只有省流量模式在当前网络上生效时才限速。")
                }
                Text("限制超前缓冲可减少流量消耗。分段请求可能让下载速率短时超过上限，限速过低可能导致卡顿。")
            }
        }
    }
    @ViewBuilder private func usage(_ value:PlaybackMediaTransfer.Snapshot) -> some View {
        if value.used >= 0,value.capacity > 0 {
            let description = bytes(value.used) + " / " + bytes(value.capacity)
            VStack(alignment:.leading,spacing:8) {
                LabeledContent("已用空间",value:description).monospacedDigit()
                ProgressView(value:min(1,Double(value.used)/Double(value.capacity)))
                    .accessibilityHidden(true)
            }.accessibilityElement(children:.combine)
                .accessibilityIdentifier("playback-cache-usage")
        } else {
            LabeledContent("已用空间",value:"暂不可用")
        }
        LabeledContent("本次缓存命中率",value:value.hitRate.map { "\(min(100,max(0,$0)))%" } ?? "暂无读取记录")
            .monospacedDigit().accessibilityIdentifier("playback-cache-hit-rate")
        LabeledContent("从缓存读取",value:bytes(value.cached)).monospacedDigit()
        LabeledContent("从网络读取",value:bytes(value.network)).monospacedDigit()
        if value.ignored > 0 {
            LabeledContent("跳过缓存",value:"\(value.ignored) 次").monospacedDigit()
        }
    }
    private var cache:some View {
        Section {
            Picker("播放缓存上限",selection:$capacity) {
                Text("128 MB").tag(128)
                Text("256 MB").tag(256)
                Text("512 MB").tag(512)
                Text("1 GB").tag(1024)
            }.disabled(clearing).accessibilityIdentifier("playback-cache-capacity")
            if let sample { usage(sample) }
            if clearing {
                ProgressView("正在清空播放缓存")
            } else {
                Button("清空播放缓存",role:.destructive) { confirming = true }
                    .disabled(sample == nil || sample?.used == 0 || phase != .active)
                    .accessibilityIdentifier("playback-cache-clear")
                    .confirmationDialog("清空本机播放缓存？",isPresented:$confirming,titleVisibility:.visible) {
                        Button("清空播放缓存",role:.destructive) { clear() }
                        Button("取消",role:.cancel) {}
                    } message: {
                        Text("仅移除本机在线播放的临时音视频分片。回看时可能重新下载，已离线下载的视频会保留。")
                    }
            }
        } header: {
            Text("播放缓存")
        } footer: {
            Text("提高上限可保留更多近期播放的分片，减少回退和重看时的重复下载。命中率按本次从缓存读取的字节数占总读取量的比例计算。")
        }
    }
    private func clear() {
        guard phase == .active,!clearing else { return }
        clearing = true
        Task { @MainActor in
            await PlaybackMediaTransfer.shared.clear()
            let updated = await PlaybackMediaTransfer.shared.snapshot()
            sample = updated
            clearing = false
        }
    }
    private func observe() async {
        let transfer = PlaybackMediaTransfer.shared
        while !Task.isCancelled,phase == .active,!clearing {
            let updated = await transfer.snapshot()
            guard !Task.isCancelled,phase == .active,!clearing else { return }
            sample = updated
            do { try await Task.sleep(for:.seconds(1)) } catch { return }
        }
    }
    var body:some View {
        Form {
            bandwidth
            cache
            Section("适用范围") {
                Text("仅对本机播放时受支持的在线 DASH 视频和音轨生效。弹幕、评论、封面、离线下载和直连线路不受影响。读取已缓存的分片不限速。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("播放网络与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:phase == .active && !clearing) {
            if phase == .active,!clearing { await observe() }
        }
        .onChange(of:capacity) {
            Task { await PlaybackMediaTransfer.shared.resize() }
        }
        .onChange(of:phase) { if phase != .active { confirming = false } }
    }
}
