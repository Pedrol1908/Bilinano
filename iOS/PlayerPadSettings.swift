// GPL-3.0 · GamepadControlSettingsScreen.kt. Read snapshots rather than
// installing GameController callbacks shared with the playback window.
import SwiftUI
import GameController

private struct PadReading:Equatable {
    typealias Key = PlayerPadConfig.Button
    var device:ObjectIdentifier?
    var controller = ""
    var held = Set<Key>()
    var available = Set<Key>()
    var reserved = false
    var left = 0,right = 0
    @MainActor static func current() -> Self {
        let device = GCController.current.flatMap { $0.extendedGamepad == nil ? nil : $0 } ??
            GCController.controllers().first { $0.extendedGamepad != nil }
        guard let device,let pad = device.extendedGamepad else { return Self() }
        var value = Self()
        value.device = ObjectIdentifier(device)
        value.controller = [device.vendorName ?? "",device.productCategory].filter { !$0.isEmpty }.joined(separator:" ")
        let inputs:[(Key,GCControllerButtonInput?)] = [
            (.a,pad.buttonA),(.b,pad.buttonB),(.x,pad.buttonX),(.y,pad.buttonY),
            (.leftShoulder,pad.leftShoulder),(.rightShoulder,pad.rightShoulder),
            (.leftStick,pad.leftThumbstickButton),(.rightStick,pad.rightThumbstickButton),
            (.menu,pad.buttonMenu),(.options,pad.buttonOptions)
        ]
        for (key,input) in inputs {
            guard let input else { continue }
            value.available.insert(key)
            if input.isPressed { value.held.insert(key) }
        }
        func percent(_ input:GCControllerButtonInput) -> Int {
            let value = input.value
            return value.isFinite ? Int((min(1,max(0,value))*100).rounded()) : 0
        }
        value.left = percent(pad.leftTrigger)
        value.right = percent(pad.rightTrigger)
        value.reserved = value.left > 10 || value.right > 10 ||
            pad.dpad.up.isPressed || pad.dpad.down.isPressed || pad.dpad.left.isPressed || pad.dpad.right.isPressed
        return value
    }
}

@MainActor struct PlayerPadSettings:View {
    private typealias Config = PlayerPadConfig
    fileprivate static var sessions = Set<UUID>()
    static var isEditing:Bool { !sessions.isEmpty }
    @Environment(\.scenePhase) private var phase
    @AppStorage(PlayerPadConfig.key) private var stored = ""
    @State private var token = UUID()
    @State private var edit:PlayerPadConfig.Slot?
    @State private var reading = PadReading()
    @State private var reset = false
    private var config:Config { Config(stored) ?? Config() }
    private var profile:Config.Profile { config.effective(reading.controller) }
    private func setting<Value>(_ path:WritableKeyPath<Config,Value>) -> Binding<Value> {
        Binding(get:{ config[keyPath:path] },set:{ value in
            var next = config
            next[keyPath:path] = value
            stored = next.encoded
        })
    }
    private func monitor() async {
        guard phase == .active else { reading = PadReading(); return }
        while !Task.isCancelled,phase == .active {
            if edit == nil {
                let value = PadReading.current()
                if value != reading { reading = value }
            }
            do { try await Task.sleep(for:.milliseconds(65)) } catch { return }
        }
    }
    private var device:some View {
        Section {
            if reading.device != nil {
                Label(reading.controller,systemImage:"gamecontroller.fill").lineLimit(2)
                LabeledContent("识别结果",value:Config.Profile.detect(reading.controller).title)
                let keys = Config.Button.allCases.filter { reading.held.contains($0) }.map { $0.label(profile) }
                LabeledContent("当前按键",value:keys.isEmpty ? "未按下" : keys.joined(separator:" + "))
                HStack(spacing:16) {
                    trigger(profile.triggers.left,value:reading.left)
                    trigger(profile.triggers.right,value:reading.right)
                }
            } else {
                Label("尚未连接支持的手柄",systemImage:"gamecontroller")
                Text("连接支持扩展布局的手柄后可直接录制。现在也能手动选择按键。").font(.footnote)
            }
            Picker("按键布局",selection:setting(\.profile)) {
                ForEach(Config.Profile.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            Toggle("互换确认和返回",isOn:setting(\.swap)).disabled(config.fixedPair)
            Toggle("Switch 自动互换",isOn:setting(\.autoSwitch)).disabled(config.fixedPair)
        } header: { Text("手柄与布局") }
        footer: {
            if config.fixedPair {
                Text("确认和返回已自定义，改用其他手柄时保留物理位置。恢复这两个键的默认映射后可使用自动互换。")
            } else {
                Text("默认用下方键确认、右侧键返回。开启任一种互换后改用右侧键确认。Switch 自动互换仅适用于 Switch 布局。")
            }
        }
    }
    private func trigger(_ label:String,value:Int) -> some View {
        ProgressView(value:Double(value),total:100) {
            Text("\(label) · \(value)%").font(.caption.monospacedDigit())
        }
    }
    private var actions:some View {
        Section {
            ForEach(Config.Slot.allCases) { slot in
                let key = config.button(slot,controller:reading.controller)
                Button { edit = slot } label: {
                    HStack {
                        Text(slot.title).foregroundStyle(.primary)
                        Spacer()
                        if let key {
                            if reading.device != nil,!reading.available.contains(key) {
                                Text("手柄不支持").font(.caption).foregroundStyle(.orange)
                            }
                            Text(key.label(profile)).font(.callout.bold())
                        } else { Text("未绑定").foregroundStyle(.secondary) }
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.accessibilityIdentifier("player-pad-slot-" + slot.rawValue)
            }
            if config.customized {
                Button("恢复全部默认按键") {
                    var next = config
                    next.resetButtons()
                    stored = next.encoded
                }
            }
        } header: { Text("按键映射") }
        footer: {
            Text("点按动作后可录制或手选按键。一个键只执行一个动作，发生冲突时可在保存前查看变化。")
        }
    }
    private var playback:some View {
        Section("播放控制") {
            Toggle("显示按键提示",isOn:setting(\.showLegend))
            if config.showLegend {
                Text(config.legend(controller:reading.controller)).font(.caption).foregroundStyle(.secondary)
            }
            Picker("按住 \(profile.triggers.right) 临时倍速",selection:setting(\.boost)) {
                ForEach(Config.rates,id:\.self) { value in Text(String(format:"%g×",value)).tag(value) }
            }
            VStack(alignment:.leading) {
                LabeledContent("摇杆死区",value:"\(Int((config.deadzone*100).rounded()))%")
                Slider(value:setting(\.deadzone),in:0.08...0.35,step:0.01)
                    .accessibilityLabel("摇杆死区")
                Text("摇杆松手后仍然触发操作时，可调大死区。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private var guide:some View {
        let left = profile.triggers.left
        return Section("组合操作") {
            Text("方向键左右快退或快进 5 秒，上下调节音量。")
            Text("按住 \(left) 再按快退或快进键，切换到上一分 P 或下一分 P。")
            Text("按住全屏键 0.52 秒可打开三连面板。")
            Text("全屏时按住 \(left) 再按右摇杆按键，可锁定或解锁。右摇杆左右控制快退或快进，上下调节画面亮度。")
        }.font(.footnote)
    }
    var body:some View {
        Form {
            if Config(stored) == nil {
                Section { Text("手柄配置无法读取，暂时显示默认设置。保存后将替换旧配置。").foregroundStyle(.orange) }
            }
            device
            playback
            actions
            guide
            Section {
                Button("还原手柄设置",role:.destructive) { reset = true }.disabled(stored.isEmpty)
                    .confirmationDialog("还原布局、按键、死区和倍速？",isPresented:$reset,titleVisibility:.visible) {
                        Button("还原默认设置",role:.destructive) { stored = "" }
                        Button("取消",role:.cancel) {}
                    }
            } footer: { Text("手柄总开关与快进步长在上一级设置中单独调整。") }
        }
        .navigationTitle("手柄设置")
        .sheet(item:$edit) { slot in
            NavigationStack { PadButtonEditor(slot:slot,stored:$stored) }
        }
        .task(id:phase) { await monitor() }
        .onAppear { Self.sessions.insert(token) }
        .onDisappear { Self.sessions.remove(token) }
    }
}

private struct PadButtonEditor:View {
    private typealias Config = PlayerPadConfig
    private typealias Key = PlayerPadConfig.Button
    let slot:PlayerPadConfig.Slot
    @Binding var stored:String
    @State private var reading = PadReading()
    @State private var token = UUID()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var recorder = PlayerPadConfig.Recorder()
    @State private var action:Action?
    private enum Action {
        case captured(Key),manual(Key),clear,standard
    }
    private var config:Config { Config(stored) ?? Config() }
    private var profile:Config.Profile { config.effective(reading.controller) }
    private var current:Key? { config.button(slot,controller:reading.controller) }
    private var selected:Key? {
        switch action {
        case .captured(let key),.manual(let key):return key
        case .standard:return config.standard(slot,controller:reading.controller)
        case .clear:return nil
        case nil:return current
        }
    }
    private var proposal:Config? {
        guard action != nil else { return nil }
        var result = config
        guard result.bind(selected,to:slot,controller:reading.controller) else { return nil }
        return result
    }
    private func reset() {
        action = nil
        recorder = .init()
    }
    private func capture() {
        guard phase == .active,action == nil,reading.device != nil else { return }
        if let key = recorder.read(reading.held,reserved:reading.reserved) { action = .captured(key) }
    }
    private func label(_ key:Key?) -> String {
        guard let key else { return "未绑定" }
        return key.label(profile) + " · " + key.position
    }
    private var recording:some View {
        Section {
            LabeledContent("当前按键",value:label(current))
            if action != nil {
                LabeledContent("保存后",value:label(selected))
                if let other = config.conflict(selected,for:slot,controller:reading.controller) {
                    if proposal == nil {
                        Text("“\(other.title)”必须绑定按键。请先为它另选一个键。").foregroundStyle(.orange)
                    } else if let current {
                        Text("“\(other.title)”将改用 \(label(current))。").foregroundStyle(.secondary)
                    } else { Text("“\(other.title)”将解除绑定。").foregroundStyle(.orange) }
                }
                if let selected,reading.device != nil,!reading.available.contains(selected) {
                    Text("当前手柄没有此按键。仅在支持该键的手柄上生效。").font(.footnote).foregroundStyle(.orange)
                }
                Button("重新录制",systemImage:"record.circle") { reset(); capture() }
            } else if reading.device == nil {
                Text("未连接手柄，可在下方手动选择。").foregroundStyle(.secondary)
            } else {
                Label(recorder.armed ? "请按下一个手柄键" : "请先松开所有按键",systemImage:"record.circle")
            }
        } header: { Text("按键录制") }
        footer: { Text("方向键和扳机保留给组合操作。录制只接受单键，保存后生效。") }
    }
    var body:some View {
        Form {
            recording
            Section("手动选择 · \(profile.title)") {
                ForEach(Key.allCases,id:\.self) { key in
                    Button { action = .manual(key) } label: {
                        HStack {
                            Text(label(key))
                            Spacer()
                            if key == selected { Image(systemName:"checkmark") }
                        }.contentShape(Rectangle())
                    }
                }
            }
            Section {
                Button("恢复此项默认按键") { action = .standard }
                if !slot.required { Button("解除绑定",role:.destructive) { action = .clear } }
            }
        }
        .navigationTitle(slot.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") {
                    guard phase == .active,let next = proposal,
                          PadReading.current().device == reading.device else { reset(); return }
                    stored = next.encoded
                    dismiss()
                }.disabled(proposal == nil || phase != .active)
            }
        }
        .task(id:phase) {
            guard phase == .active else { reading = PadReading(); reset(); return }
            while phase == .active,!Task.isCancelled {
                let value = PadReading.current()
                if value.device != reading.device { reset() }
                if value != reading {
                    reading = value
                    capture()
                }
                do { try await Task.sleep(for:.milliseconds(20)) } catch { return }
            }
        }
        .onAppear { PlayerPadSettings.sessions.insert(token) }
        .onDisappear { PlayerPadSettings.sessions.remove(token) }
        .onChange(of:stored) { reset(); capture() }
    }
}
