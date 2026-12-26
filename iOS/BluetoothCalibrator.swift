// GPL-3.0 · BluetoothAvSyncCalibratorDialog and PlayerAudioBluetoothDialog.
import SwiftUI
import Combine
import AVFoundation
import AVFAudio

private struct BluetoothCalibrationVisit:Identifiable {
    let id = UUID()
    let output:BluetoothCalibratorPolicy.Output
    let label,key:String
    let scope:HistoryScope
    let initial:Int

    @MainActor static func current(_ engine:Transport) -> BluetoothCalibratorPolicy.Output? {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        guard ports.count == 1,let port = ports.first,!port.uid.isEmpty,
              port.portType != .airPlay else { return nil }
        return .init(revision:engine.outputRevision,kind:port.portType.rawValue,uid:port.uid)
    }
    @MainActor init?(_ engine:Transport,library:Library) {
        guard let route = Self.current(engine),let source = engine.source else { return nil }
        output = route
        label = engine.routeLabel
        key = source.key
        initial = engine.syncOffset
        scope = library.historyScope
        guard accepts(engine,library:library) else { return nil }
    }
    @MainActor func accepts(_ engine:Transport,library:Library) -> Bool {
        guard library.activeVideo === engine,!library.privacy.locked,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              engine.source?.key == key,engine.hasSeparateAudio,!engine.busy,!engine.live,
              !engine.usingProjection,!engine.player.isExternalPlaybackActive,
              !engine.dlna.active,!engine.dlna.busy,!engine.inPictureInPicture,
              !engine.requestingPicture,engine.error == nil,engine.syncOffset == initial else { return false }
        return output.accepts(Self.current(engine))
    }
}

struct BluetoothCalibratorButton:View {
    let engine:Transport
    @Environment(Library.self) private var library
    @State private var visit:BluetoothCalibrationVisit?
    @State private var unavailable = false
    var body:some View {
        Button {
            guard let next = BluetoothCalibrationVisit(engine,library:library) else {
                unavailable = true
                return
            }
            visit = next
        } label: {
            Label("闪光与节拍校准",systemImage:"metronome")
        }
        .accessibilityIdentifier("playback-calibrator-open")
        .alert("暂时无法校准",isPresented:$unavailable) {
            Button("好",role:.cancel) {}
        } message: {
            Text("请在本机播放音画分轨视频，确认只连接一个音频输出，再试一次。")
        }
        .sheet(item:$visit) { item in
            BluetoothCalibrator(engine:engine,visit:item).id(item.id)
        }
    }
}

private struct BluetoothCalibrator:View {
    let engine:Transport
    let visit:BluetoothCalibrationVisit
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var offset:Int
    @State private var flash = false
    @State private var failed = false
    @State private var expired = false
    @State private var preview:UUID?
    @State private var pulse:AVAudioPlayer?

    init(engine:Transport,visit:BluetoothCalibrationVisit) {
        self.engine = engine
        self.visit = visit
        _offset = State(initialValue:SoundCalibration.normalize(visit.initial))
    }
    private var valid:Bool {
        !expired && phase == .active && visit.accepts(engine,library:library)
    }
    private func stop() {
        preview = nil
        pulse?.stop()
        pulse = nil
        flash = false
    }
    private func expire() {
        stop()
        expired = true
    }
    private func apply() {
        stop()
        // Re-sample the real output synchronously after stopping the tone.
        guard valid else { expire(); return }
        engine.calibrate(offset)
        dismiss()
    }
    private func toggle() {
        guard preview == nil else { stop(); return }
        guard valid else { expire(); return }
        failed = false
        preview = UUID()
    }
    private func run(_ ticket:UUID) async {
        guard preview == ticket,!Task.isCancelled else { return }
        defer { if preview == ticket { stop() } }
        guard valid else { expire(); return }
        do {
            let sound = try AVAudioPlayer(data:BluetoothCalibratorPolicy.pulse())
            guard sound.prepareToPlay() else { failed = true; return }
            pulse = sound
            let clock = ContinuousClock()
            while !Task.isCancelled,preview == ticket {
                let start = clock.now
                for event in BluetoothCalibratorPolicy.beat(offset) {
                    let time = start.advanced(by:.milliseconds(event.at))
                    if time > clock.now { try await clock.sleep(until:time) }
                    guard !Task.isCancelled,preview == ticket else { return }
                    guard valid else { expire(); return }
                    switch event.action {
                    case .light:flash = true
                    case .dark:flash = false
                    case .click:
                        sound.currentTime = 0
                        guard sound.play() else { failed = true; return }
                    }
                }
                try await clock.sleep(until:start.advanced(by:.milliseconds(BluetoothCalibratorPolicy.period)))
            }
        } catch is CancellationError {
            return
        } catch {
            if preview == ticket { failed = true }
        }
    }
    private var controls:some View {
        VStack(spacing:18) {
            Text(visit.label).font(.subheadline).foregroundStyle(.secondary)
            Circle().fill(flash ? Color.accentColor : Color.secondary.opacity(0.18))
                .frame(width:48,height:48).accessibilityHidden(true)
                .transaction { $0.animation = nil }
            if expired {
                Text("播放状态或音频输出已改变。请关闭后重新校准。")
            } else if failed {
                Text("节拍播放失败，请确认音频设备已连接后重试。")
            } else {
                Text("请先调低耳机音量。看圆点闪光，听节拍，拖动滑块让两者同时出现。滑块从下一拍起生效。")
            }
            Button(preview == nil ? "播放节拍" : "停止节拍",action:toggle)
                .buttonStyle(.borderedProminent).disabled(!valid)
                .accessibilityIdentifier("playback-calibrator-beat")
            Text(SoundCalibration.label(offset)).monospacedDigit()
            Slider(value:Binding(get:{ Double(offset) },set:{ value in
                if value.isFinite { offset = SoundCalibration.normalize(Int(value.rounded())) }
            }),in:-300...300,step:25)
                .disabled(!valid)
                .accessibilityLabel("音画偏移")
                .accessibilityValue(SoundCalibration.label(offset))
                .accessibilityIdentifier("playback-calibrator-offset")
            Text("声音慢往左调，声音快往右调。每格 25 毫秒，点“应用”后才会改变视频的音画同步。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).padding()
    }
    var body:some View {
        let ticket = preview
        NavigationStack {
            ScrollView { controls }
                .navigationTitle("音画同步校准").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("取消") { stop(); dismiss() }
                    }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("应用",action:apply).disabled(!valid)
                            .accessibilityIdentifier("playback-calibrator-apply")
                    }
                }
        }
        .task(id:ticket) { if let ticket { await run(ticket) } }
        .onChange(of:valid,initial:true) { if !valid { expire() } }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)
            .receive(on:DispatchQueue.main)) { _ in
                if !valid { expire() }
            }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)
            .receive(on:DispatchQueue.main)) { _ in expire() }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.mediaServicesWereResetNotification)
            .receive(on:DispatchQueue.main)) { _ in expire() }
        .onDisappear { stop() }
    }
}
