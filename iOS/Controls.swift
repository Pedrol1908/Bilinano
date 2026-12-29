// GPL-3.0 · PlayerKeyboardPolicy, GamepadControlEngine and ForegroundMessageSync.
import SwiftUI
import GameController
import UIKit

// SwiftUI registers the shortcuts on its hosting controller. A transparent
// responder in that same hierarchy can restore the route after a sheet or a
// rotation, without installing another set of key handlers on the window.
@MainActor @Observable private final class PlaybackKeyWindow {
    @ObservationIgnored weak var target:PlaybackKeyTarget?
    var generation:UUID?
    func accepts(_ id:UUID) -> Bool {
        generation == id && target?.generation == id && target?.available == true
    }
}

@MainActor private final class PlaybackKeyTarget:UIView {
    weak var state:PlaybackKeyWindow?
    private(set) var generation:UUID?
    private var pending:Task<Void,Never>?
    private weak var editor:UIView?
    private(set) var loss:UInt = 0
    var available:Bool {
        guard let window,window.isKeyWindow,window.windowScene?.activationState == .foregroundActive,
              editor?.isFirstResponder != true else { return false }
        var parent = window.rootViewController
        while let modal = parent?.presentedViewController {
            guard !modal.isBeingDismissed,let view = modal.viewIfLoaded,isDescendant(of:view) else { return false }
            parent = modal
        }
        return true
    }
    override var canBecomeFirstResponder:Bool {
        available && GCKeyboard.coalesced != nil && !UIAccessibility.isVoiceOverRunning &&
            !UIAccessibility.isSwitchControlRunning && generation != nil
    }
    override func resignFirstResponder() -> Bool {
        let held = isFirstResponder
        let success = super.resignFirstResponder()
        if held && success { loss &+= 1 }
        return success
    }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { false }

    private func activeEditor(in view:UIView) -> UIView? {
        if view.isFirstResponder,view is any UITextInput { return view }
        for child in view.subviews {
            if let field = activeEditor(in:child) { return field }
        }
        return nil
    }
    // Never end editing or change the key window. Check an already active
    // editor too, as its begin-edit notification may predate this view.
    func request(_ id:UUID) -> Bool {
        guard generation == id,canBecomeFirstResponder,let window else { return false }
        if let field = activeEditor(in:window) {
            editor = field
            refresh()
            return false
        }
        return becomeFirstResponder()
    }
    func releaseFocus() {
        if isFirstResponder { _ = resignFirstResponder() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        editor = nil
        if let window {
            for name in [UIWindow.didBecomeKeyNotification,UIWindow.didResignKeyNotification] {
                center.addObserver(self,selector:#selector(changed(_:)),name:name,object:window)
            }
            for name in [UIScene.didActivateNotification,UIScene.willDeactivateNotification] {
                center.addObserver(self,selector:#selector(changed(_:)),name:name,object:window.windowScene)
            }
            for name in [UITextField.textDidBeginEditingNotification,UITextField.textDidEndEditingNotification,
                         UITextView.textDidBeginEditingNotification,UITextView.textDidEndEditingNotification,
                         Notification.Name.GCKeyboardDidConnect,Notification.Name.GCKeyboardDidDisconnect] {
                center.addObserver(self,selector:#selector(changed(_:)),name:name,object:nil)
            }
        }
        refresh()
    }
    @objc private func changed(_ notification:Notification) {
        if let view = notification.object as? UIView,!(view is UIWindow) {
            guard view.window === window || editor === view else { return }
        }
        refresh()
    }
    private func refresh() {
        pending?.cancel()
        generation = nil
        pending = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled,let self,let state = self.state else { return }
            guard let window = self.window else {
                if state.target === self { state.target = nil; state.generation = nil }
                return
            }
            self.editor = self.activeEditor(in:window)
            let id = window.isKeyWindow && window.windowScene?.activationState == .foregroundActive &&
                self.editor == nil ? UUID() : nil
            self.generation = id
            state.target = self
            state.generation = id
            if id == nil { self.releaseFocus() }
        }
    }
    func detach() {
        pending?.cancel()
        NotificationCenter.default.removeObserver(self)
        generation = nil
        releaseFocus()
        state = nil
    }
}

private struct PlaybackKeyAnchor:UIViewRepresentable {
    let state:PlaybackKeyWindow
    func makeUIView(context:Context) -> PlaybackKeyTarget {
        let target = PlaybackKeyTarget()
        target.state = state
        target.isAccessibilityElement = false
        return target
    }
    func updateUIView(_ target:PlaybackKeyTarget,context:Context) {}
    static func dismantleUIView(_ target:PlaybackKeyTarget,coordinator:()) { target.detach() }
}

private extension PlayerKey {
    var equivalent:KeyEquivalent {
        switch name {
        case "space": return .space
        case "enter": return .return
        case "esc": return .escape
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "up": return .upArrow
        case "down": return .downArrow
        default: return KeyEquivalent(Character(name))
        }
    }
}

// The settings and playback views both resolve the same single-key and
// Shift shortcuts. Keep the hidden shortcut buttons out of text input focus.
struct PlaybackInputs:ViewModifier {
    let engine:Transport
    let enabled:Bool
    let expanded:Bool
    let custom:Bool
    let escapeEnabled:Bool
    let exitExpanded:()->Void
    let pageAction:(PlayerShortcut)->Void
    @State private var window = PlaybackKeyWindow()
    @State private var activeKey:Session?
    private struct Session:Hashable {
        let generation:UUID
        let detail,receiver:UUID?
        let output:UUID
        let player:ObjectIdentifier
        let media:String?
        let expanded,custom,enabled,locked,escape:Bool
        let saved:String
    }
    @AppStorage("keyboardControls") private var keyboard = true
    @AppStorage(PlayerKeyMap.preference) private var saved = ""
    @AppStorage("gamepad") private var gamepad = false
    @AppStorage("jumpSeconds") private var step = 10
    @AppStorage("danmaku") private var danmaku = true
    @Environment(\.scenePhase) private var phase
    private var gamepadEnabled:Bool {
        enabled && !engine.controlsLocked && phase == .active && !engine.inPictureInPicture &&
            !engine.requestingPicture && window.generation != nil
    }
    private var keyboardSession:Session? {
        guard keyboard,let generation = window.generation,phase == .active,!engine.live,!engine.audioOnly,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.portraitPager,
              !engine.storySwitching,engine.storyPrompt == nil,!engine.usingProjection,
              !engine.inFullScreen || custom,enabled || escapeEnabled else { return nil }
        return .init(generation:generation,detail:engine.seat.detail,receiver:engine.dlna.sessionID,
            output:engine.outputRevision,player:ObjectIdentifier(engine.player),media:engine.source?.key,
            expanded:expanded,custom:custom,enabled:enabled,locked:engine.controlsLocked,
            escape:escapeEnabled,saved:saved)
    }
    private var bindings:[PlayerKey:PlayerKeyAction] {
        (PlayerKeyMap(saved) ?? PlayerKeyMap()).bindings(
            enabled:enabled && engine.ready && !engine.busy && engine.error == nil,
            locked:engine.controlsLocked,expanded:expanded,custom:custom,exit:escapeEnabled)
    }
    private func run(_ key:PlayerKey,session:Session) {
        guard session == activeKey,session == keyboardSession,window.accepts(session.generation),
              let action = bindings[key] else { return }
        if action == .exit { exitExpanded(); return }
        guard let slot = engine.applyPlayerKey(action) else { return }
        if slot == .danmaku {
            danmaku.toggle()
            engine.showFeedback(.message(danmaku ? "弹幕已开启" : "弹幕已关闭","text.bubble"))
            return
        }
        pageAction(slot)
    }
    private func settle(_ session:Session?) async {
        activeKey = nil
        guard let session else { window.target?.releaseFocus(); return }
        do { try await Task.sleep(for:.milliseconds(17)) } catch { return }
        guard !Task.isCancelled,session == keyboardSession,let target = window.target,
              target.generation == session.generation else { return }
        // Keep the standard SwiftUI shortcuts available even if UIKit
        // does not expose the attached keyboard through GameController.
        activeKey = session
        guard GCKeyboard.coalesced != nil else { target.releaseFocus(); return }
        func now() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
        var policy = PlayerKeyboardFocus(nowMS:now())
        var loss = target.loss
        while !Task.isCancelled,session == keyboardSession,window.target === target,
              target.generation == session.generation {
            let focused = target.isFirstResponder && target.available && target.loss == loss
            loss = target.loss
            let step = policy.step(hasFocus:focused,nowMS:now())
            switch step {
            case .settled:return
            case .request:
                if target.request(session.generation) { continue }
            case .wait:break
            }
            let delay = step == .wait ? min(17,policy.delayMS) : policy.delayMS
            do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
        }
    }
    @ViewBuilder private func shortcuts(_ session:Session) -> some View {
        let actions = bindings
        let keys = actions.keys.sorted { $0.name == $1.name ? !$0.shift && $1.shift : $0.name < $1.name }
        ZStack {
            ForEach(keys,id:\.self) { key in
                if let action = actions[key] {
                    Button(action.title) { run(key,session:session) }
                        .keyboardShortcut(key.equivalent,modifiers:key.shift ? [.shift] : [])
                }
            }
        }.frame(width:1,height:1).clipped().opacity(0.001).accessibilityHidden(true).allowsHitTesting(false)
    }
    func body(content:Content) -> some View {
        let session = keyboardSession
        content
            .background {
                PlaybackKeyAnchor(state:window).frame(width:1,height:1).accessibilityHidden(true)
                if let session,activeKey == session { shortcuts(session) }
            }
            .task(id:session) { await settle(session) }
            .onDisappear { activeKey = nil; window.target?.releaseFocus() }
            .task(id:"\(gamepadEnabled)-\(gamepad)-\(phase)-\(window.generation?.uuidString ?? "")") {
                guard gamepadEnabled,gamepad,let generation = window.generation else { return }
                var last = Set<Int>()
                while !Task.isCancelled {
                    if window.accepts(generation),
                       let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad {
                        let controls = [pad.buttonA,pad.dpad.left,pad.dpad.right,pad.buttonY]
                        let down = Set(controls.indices.filter { controls[$0].isPressed })
                        let pressed = down.subtracting(last)
                        if pressed.contains(0) { engine.surfaceToggle(session:engine.dlna.sessionID) }
                        if pressed.contains(1) { seek(-1) }
                        if pressed.contains(2) { seek(1) }
                        if pressed.contains(3) { danmaku.toggle() }
                        last = down
                    }
                    do { try await Task.sleep(for:.milliseconds(65)) } catch { return }
                }
            }
    }
    private func seek(_ direction:Int) {
        if !engine.live { engine.surfaceSeek(engine.surfaceClock + Double(direction * step),session:engine.dlna.sessionID) }
    }
}

private struct PlayerKeyEditor:View {
    let slot:PlayerShortcut
    @Binding var saved:String
    @Environment(\.dismiss) private var dismiss
    @State private var name:String
    @State private var shift:Bool
    init(slot:PlayerShortcut,saved:Binding<String>) {
        self.slot = slot; _saved = saved
        let original = (PlayerKeyMap(saved.wrappedValue) ?? PlayerKeyMap())[slot]
        _name = State(initialValue:original.name)
        _shift = State(initialValue:original.shift)
    }
    private var key:PlayerKey { PlayerKey(name,shift:shift) }
    private var map:PlayerKeyMap { PlayerKeyMap(saved) ?? PlayerKeyMap() }
    private func replacement(_ other:PlayerShortcut) -> PlayerKey {
        var new = map
        new.bind(key,to:slot)
        return new[other]
    }
    var body:some View {
        Form {
            Section {
                Picker("按键",selection:$name) {
                    ForEach(PlayerKey.choices,id:\.self) { name in Text(PlayerKey(name).title).tag(name) }
                }
                Toggle("同时按住 Shift",isOn:$shift)
                LabeledContent(slot.label,value:key.title)
            } footer: {
                if let other = map.conflict(key,for:slot) {
                    Text("保存后「\(other.label)」将改用 \(replacement(other).title)。")
                } else if let previous = map.bindings(enabled:true,locked:false,expanded:false,custom:true,exit:false)[key],
                          previous != .slot(slot) {
                    Text("保存后该按键将替代「\(previous.title)」。")
                }
            }
            Button("恢复默认按键") { name = slot.defaultKey; shift = false }
        }
        .navigationTitle(slot.label)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") {
                    var edited = map
                    edited.bind(key,to:slot)
                    saved = edited.encoded
                    dismiss()
                }
            }
        }
    }
}

struct PlayerInputSettings: View {
    @AppStorage("keyboardControls") private var keyboard = true
    @AppStorage(PlayerKeyMap.preference) private var saved = ""
    @AppStorage("gamepad") private var gamepad = false
    @AppStorage("jumpSeconds") private var step = 10
    var body:some View {
        let map = PlayerKeyMap(saved) ?? PlayerKeyMap()
        Form {
            Section {
                Toggle("视频键盘快捷键",isOn:$keyboard)
                ForEach(PlayerShortcut.allCases) { slot in
                    NavigationLink {
                        PlayerKeyEditor(slot:slot,saved:$saved)
                    } label: { LabeledContent(slot.label,value:map[slot].title) }
                }
                if !saved.isEmpty { Button("恢复全部默认按键") { saved = "" } }
            } footer: { Text("支持单键和 Shift 组合。输入文字、直播和画中画期间停用。全屏快捷键仅用于自定义播放器，锁定时仅可解锁。") }
            Section("其他默认按键") {
                LabeledContent("播放或暂停 · 全屏",value:"K · 回车")
                LabeledContent("后退或前进 5 秒",value:"← / →")
                LabeledContent("后退或前进 10 秒",value:"⇧ ← / ⇧ →")
                LabeledContent("后退 10 秒",value:"J")
                LabeledContent("音量",value:"↑ / ↓")
                LabeledContent("定位到 0% 至 90%",value:"0 – 9")
                LabeledContent("1 倍速或 2 倍速",value:"⇧ 1 / ⇧ 2")
                LabeledContent("退出自定义全屏",value:"Esc")
            }
            Section("已配对的扩展手柄") {
                Toggle("使用手柄控制",isOn:$gamepad)
                LabeledContent("播放或暂停",value:"A")
                LabeledContent("快退或快进",value:"方向键")
                LabeledContent("显示或隐藏弹幕",value:"Y")
            }
            Stepper("手柄每次跳转 \(step) 秒",value:$step,in:5...60,step:5)
        }.navigationTitle("键盘和手柄")
    }
}
struct NotificationOptions: View {
    @AppStorage("messageBadge") private var show = false
    @AppStorage("countPrivate") private var mail = true
    @AppStorage("countReply") private var reply = true
    @AppStorage("countLike") private var like = true
    @AppStorage("countAt") private var at = true
    @AppStorage("countSystem") private var system = true
    var body: some View {
        Form {
            Section {
                NavigationLink("自定义推送") { PushSettings() }
                Toggle("前台未读角标",isOn:$show)
            } footer: { Text("登录后在应用前台每 2 分钟更新「我的」角标。单个会话的免打扰可在私信右上角设置。") }
            if show {
                Section("计入角标的消息") {
                    Toggle("私信",isOn:$mail); Toggle("回复",isOn:$reply)
                    Toggle("提到我",isOn:$at); Toggle("赞",isOn:$like); Toggle("系统通知",isOn:$system)
                }
            }
        }.navigationTitle("消息提醒")
    }
}

struct FeedBadges: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("messageBadge") private var show = false
    @AppStorage("countPrivate") private var mail = true
    @AppStorage("countReply") private var reply = true
    @AppStorage("countLike") private var like = true
    @AppStorage("countAt") private var at = true
    @AppStorage("countSystem") private var system = true
    func body(content:Content) -> some View {
        let mask = [show,mail,reply,like,at,system].map { $0 ? "1" : "0" }.joined()
        return content.task(id:"\(mask)-\(phase)-\(library.account?.id ?? 0)") {
            guard show, let me = library.account else { library.unread = 0; return }
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let counts = try await Service.shared.request(.getFeedUnread,["mobi_app":"web","build":"0","web_location":"333.1365"])
                    var total = 0
                    for (include,key) in [(reply,"reply"),(at,"at"),(like,"like"),(system,"sys_msg")] where include {
                        total += min(9999,max(0,counts[key].int))
                    }
                    if mail {
                        let data = try await Service.shared.request(.getUnreadCount,["unread_type":"0","show_unfollow_list":"1","show_dustbin":"1","mobi_app":"web"])
                        total += min(9999,max(0,data["follow_unread"].int)) + min(9999,max(0,data["unfollow_unread"].int))
                    }
                    try Task.checkCancellation()
                    if library.account?.id == me.id { library.unread = total }
                } catch is CancellationError { return }
                catch { /* Preserve the last successful count on an intermittent network. */ }
                do { try await Task.sleep(for:.seconds(120)) } catch { return }
            }
        }
    }
}
