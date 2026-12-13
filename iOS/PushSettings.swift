// GPL-3.0 · CustomPushSettingsScreen, PushIngressRouter and BiliPaiNotificationDispatcher.
// The Apple transport delivers the upstream v1 envelope under the "bilipai" key.
import SwiftUI
import UserNotifications
import LocalAuthentication

@MainActor @Observable final class PushCenter {
    static let shared = PushCenter()
    var token = ""
    var status = ""
    var enabled = UserDefaults.standard.bool(forKey:"apnsOptIn") {
        didSet { UserDefaults.standard.set(enabled,forKey:"apnsOptIn") }
    }
    private var pending = Set<String>()
    func permission() async throws {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
        guard granted else { throw Failure("请在系统设置中授权 BiliPai 发送通知") }
    }
    func register() async throws {
        guard try PushConfig.read() != nil else { throw Failure("请先保存密钥") }
        try await permission()
        enabled = true
        status = "等待 Apple 推送服务注册"
        UIApplication.shared.registerForRemoteNotifications()
    }
    func disable() {
        enabled = false
        token = ""
        status = ""
        UIApplication.shared.unregisterForRemoteNotifications()
    }
    func receive(_ bytes:Data, local:Bool = false) async throws -> Bool {
        guard local || enabled, let config = try PushConfig.read() else { return false }
        let message = try PushMessage(bytes,config:config)
        let id = message.digest
        let defaults = UserDefaults.standard
        guard !(defaults.stringArray(forKey:"pushSeen") ?? []).contains(id), pending.insert(id).inserted else { return false }
        defer { pending.remove(id) }
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.sound = .default
        content.threadIdentifier = message.group.or(message.type)
        if let url = message.url { content.userInfo = ["target":url.absoluteString] }
        let request = UNNotificationRequest(identifier:id,content:content,trigger:nil)
        try await UNUserNotificationCenter.current().add(request)
        let existing = defaults.stringArray(forKey:"pushSeen") ?? []
        defaults.set(Array(([id] + existing).prefix(512)),forKey:"pushSeen")
        return true
    }
}

final class NotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application:UIApplication,didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        if PushCenter.shared.enabled { application.registerForRemoteNotifications() }
        return true
    }
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token:Data) {
        guard PushCenter.shared.enabled else { return }
        PushCenter.shared.token = token.map { String(format:"%02x",$0) }.joined()
        PushCenter.shared.status = "设备注册成功，仍需向自己的发送端配置令牌"
    }
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error) {
        PushCenter.shared.enabled = false
        PushCenter.shared.token = ""
        PushCenter.shared.status = "注册失败，请检查签名是否包含推送权限。" + error.localizedDescription
    }
    func application(_ application:UIApplication,didReceiveRemoteNotification info:[AnyHashable:Any],
                     fetchCompletionHandler done:@escaping (UIBackgroundFetchResult)->Void) {
        guard let payload = info["bilipai"] else { done(.noData); return }
        do {
            let raw:Data
            if let text = payload as? String { raw = Data(text.utf8) }
            else { raw = try JSONSerialization.data(withJSONObject:payload,options:.fragmentsAllowed) }
            Task { @MainActor in
                do { done(try await PushCenter.shared.receive(raw) ? .newData : .noData) }
                catch { done(.failed) }
            }
        } catch { done(.failed) }
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list,.sound]
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let value = response.notification.request.content.userInfo["target"] as? String,
              let url = PushMessage.safeURL(value) else { return }
        await UIApplication.shared.open(url)
    }
}

struct PushSettings: View {
    @State private var center = PushCenter.shared
    @State private var configured = false
    @State private var unavailable: String?
    @State private var error: String?
    @State private var editing = ""
    @State private var pending: PushConfig?
    @State private var scan = false
    @State private var qr: String?
    @State private var confirmingReset = false
    @State private var active = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Form {
            Section {
                LabeledContent("共享密钥",value:configured ? "保存在钥匙串" : unavailable == nil ? "未配置" : "暂不可用")
                if let unavailable { Text(unavailable).font(.footnote).foregroundStyle(.secondary) }
                Button(configured ? "生成替换密钥" : "生成随机密钥") { pending = PushConfig.generate() }
                Button("扫描配置二维码") { scan = true }
                SecureField("或粘贴 BiliPai 配置 JSON",text:$editing).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("检查配置") { parse(editing) }.disabled(editing.trimmed.isEmpty)
                if configured {
                    Button("认证并显示配置二维码") {
                        perform {
                            try await authenticate()
                            guard let config = try PushConfig.read() else { throw Failure("没有可导出的配置") }
                            qr = try config.transfer()
                        }
                    }
                    Button("清除推送配置",role:.destructive) { confirmingReset = true }
                }
            } header: { Text("BiliPai 加密推送") } footer: {
                Text("兼容上游 AES-256-GCM v1 密钥。二维码包含密钥，只能给你自己的设备使用。不会导入 Android 设备令牌或向网关发送数据。")
            }
            if configured {
                Section {
                    Button("发送本机加密测试通知") {
                        perform {
                            guard let config = try PushConfig.read() else { throw Failure("请重新配置密钥") }
                            try await center.permission()
                            if try await center.receive(PushMessage.sample(config),local:true) { center.status = "已向系统提交通知" }
                        }
                    }
                    if center.enabled {
                        Button("停用远程通知",role:.destructive) { center.disable() }
                    } else {
                        Button("注册 Apple 远程通知") { perform { try await center.register() } }
                    }
                    if !center.status.isEmpty { Text(center.status).font(.footnote) }
                    if !center.token.isEmpty {
                        DisclosureGroup("此设备 APNs 令牌") { Text(center.token).font(.caption.monospaced()).textSelection(.enabled).privacySensitive() }
                    }
                } header: { Text("通知通道") } footer: {
                    Text("本机测试无需服务器。远程通道需要带推送权限的签名和自己的 APNs 发送端。系统可能延迟或限制后台静默推送。Android 的 UnifiedPush 和 FCM 令牌无法在这里注册。")
                }
            }
        }.navigationTitle("自定义推送")
            .disabled(active)
            .onAppear { checkAccess() }
            .onChange(of:phase) { if phase == .background { qr = nil; editing = ""; pending = nil }; if phase == .active { checkAccess() } }
            .sheet(isPresented:$scan) {
                NavigationStack {
                    ReaderCamera { value in
                        guard scan else { return }
                        scan = false; parse(value)
                    }.navigationTitle("扫描推送配置").toolbar { Button("关闭") { scan = false } }
                }
            }
            .sheet(isPresented:Binding(get:{ qr != nil },set:{ if !$0 { qr = nil } })) {
                if let qr {
                    VStack {
                        Text("包含共享密钥，请勿分享").font(.headline)
                        TransferImage(code:qr)
                        Button("关闭") { self.qr = nil }
                    }.padding().privacySensitive()
                }
            }
            .confirmationDialog(configured ? "替换密钥后，旧密钥加密的消息将无法接收。" : "保存这份推送配置？",
                                isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),titleVisibility:.visible,presenting:pending) { value in
                Button("验证身份并保存") {
                    perform {
                        try await authenticate()
                        try PushConfig.save(value)
                        configured = true; pending = nil; center.status = "配置已保存"
                    }
                }
            } message: { value in
                Text(value.relayUrl.isEmpty ? "只保存共享密钥，不会开启远程通知。" : "保留中转配置 \(URL(string:value.relayUrl)?.host ?? "")，不主动连接。")
            }
            .confirmationDialog("清除密钥并注销远程通知？",isPresented:$confirmingReset,titleVisibility:.visible) {
                Button("清除",role:.destructive) {
                    perform { try await authenticate(); try PushConfig.save(nil); center.disable(); configured = false }
                }
            }.problem($error)
    }
    private func checkAccess() {
        do { configured = try PushConfig.read() != nil; unavailable = nil }
        catch { configured = false; unavailable = error.localizedDescription }
    }
    private func parse(_ value: String) {
        editing = ""
        do { pending = try PushConfig.parse(value,current:PushConfig.read()) }
        catch { self.error = "配置无效，请检查密钥、版本和网关地址。" }
    }
    private func authenticate() async throws {
        guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"验证身份以管理 BiliPai 推送密钥")
        else { throw Failure("未通过设备验证") }
    }
    private func perform(_ block: @escaping @MainActor () async throws -> Void) {
        guard !active else { return }
        active = true
        Task {
            defer { active = false }
            do { try await block() }
            catch { self.error = error.localizedDescription }
        }
    }
}
