// GPL-3.0 · PlayerKeyboardPolicy, GamepadControlEngine and ForegroundMessageSync.
import SwiftUI
import GameController

struct PlaybackInputs: ViewModifier {
    let engine: Transport
    let enabled: Bool
    let expanded:Bool
    let escapeEnabled:Bool
    let exitExpanded:()->Void
    @State private var editingText = false
    @State private var activeKey:String?
    @AppStorage("keyboardControls") private var keyboard = true
    @AppStorage("gamepad") private var gamepad = false
    @AppStorage("jumpSeconds") private var step = 10
    @AppStorage("danmaku") private var danmaku = true
    @Environment(\.scenePhase) private var phase
    private var keyboardSession:String? {
        guard keyboard,phase == .active,!engine.live,!engine.inPictureInPicture,!editingText,
              enabled || escapeEnabled else { return nil }
        return "\(expanded)-\(enabled)-\(escapeEnabled)-\(engine.source?.key ?? "")"
    }
    func body(content:Content) -> some View {
        content
            .background {
                if let session = keyboardSession,activeKey == session {
                    HStack {
                        if enabled {
                            Button("播放或暂停") { engine.toggle() }.keyboardShortcut(.space,modifiers:[])
                            Button("快进") { seek(1) }.keyboardShortcut(.rightArrow,modifiers:[])
                            Button("快退") { seek(-1) }.keyboardShortcut(.leftArrow,modifiers:[])
                            Button("切换弹幕") { danmaku.toggle() }.keyboardShortcut("d",modifiers:[])
                        }
                        if escapeEnabled {
                            Button("退出全屏",action:exitExpanded).keyboardShortcut(.escape,modifiers:[])
                        }
                    }.frame(width:1,height:1).clipped().opacity(0.001).accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            // Register shortcuts after the foreground layout becomes active,
            // without taking first responder from a text field or presenting a software keyboard.
            .task(id:keyboardSession) {
                activeKey = nil
                guard let session = keyboardSession else { return }
                do { try await Task.sleep(for:.milliseconds(17)) } catch { return }
                if !Task.isCancelled,session == keyboardSession { activeKey = session }
            }
            .onReceive(NotificationCenter.default.publisher(for:UITextField.textDidBeginEditingNotification)) { _ in editingText = true }
            .onReceive(NotificationCenter.default.publisher(for:UITextField.textDidEndEditingNotification)) { _ in editingText = false }
            .onReceive(NotificationCenter.default.publisher(for:UITextView.textDidBeginEditingNotification)) { _ in editingText = true }
            .onReceive(NotificationCenter.default.publisher(for:UITextView.textDidEndEditingNotification)) { _ in editingText = false }
            .task(id:"\(enabled)-\(gamepad)-\(phase)-\(editingText)") {
                guard enabled,gamepad,!editingText,phase == .active else { return }
                var last = Set<Int>()
                while !Task.isCancelled {
                    if let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad {
                        let controls = [pad.buttonA,pad.dpad.left,pad.dpad.right,pad.buttonY]
                        let down = Set(controls.indices.filter { controls[$0].isPressed })
                        let pressed = down.subtracting(last)
                        if pressed.contains(0) { engine.toggle() }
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
        if !engine.live { engine.seek(engine.clock + Double(direction * step)) }
    }
}
struct PlayerInputSettings: View {
    @AppStorage("keyboardControls") private var keyboard = true
    @AppStorage("gamepad") private var gamepad = false
    @AppStorage("jumpSeconds") private var step = 10
    var body: some View {
        Form {
            Section {
                Toggle("视频键盘快捷键",isOn:$keyboard)
                LabeledContent("暂停或播放",value:"空格")
                LabeledContent("快退或快进",value:"← / →")
                LabeledContent("显示或隐藏弹幕",value:"D")
                LabeledContent("退出自定义全屏",value:"Esc")
            } footer: { Text("评论输入与直播期间停用键盘快捷键。") }
            Section("已配对的扩展手柄") {
                Toggle("使用手柄控制",isOn:$gamepad)
                LabeledContent("播放或暂停",value:"A")
                LabeledContent("快退或快进",value:"方向键")
                LabeledContent("显示或隐藏弹幕",value:"Y")
            }
            Stepper("每次跳转 \(step) 秒",value:$step,in:5...60,step:5)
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
