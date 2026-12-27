// GPL-3.0 · video-bookmarks.handleWebhookSync, BpxNetworkGuard public HTTPS rules.
import SwiftUI
import Security
import Network

// The saved address, method and bearer secret change atomically. Only an
// unchanged, exact endpoint in the same primary account can inherit a token.
@MainActor private enum BookmarkHookVault {
    typealias Policy = VideoBookmarkSyncPolicy
    static let changed = Notification.Name("BiliPai.VideoBookmarkWebhook.changed")
    private struct Slot:Codable {
        let settings:Policy.Settings
        let token:String
    }
    private static var failure:Failure { Failure("无法访问同步设置，请解锁设备后重试。") }
    private static var staleSettings:Failure { Failure("同步设置已变更，请重新打开确认。") }
    private static func attributes(_ scope:HistoryScope) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "BiliPai") + ".VideoBookmarkWebhook",
         kSecAttrAccount as String:"primary.\(scope.primary)",kSecAttrSynchronizable as String:false]
    }
    private static func read(_ scope:HistoryScope) throws -> Slot? {
        var query = attributes(scope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value:CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,let bytes = value as? Data,
              let slot = try? JSONDecoder().decode(Slot.self,from:bytes),
              Policy.endpoint(slot.settings.endpoint.absoluteString) == slot.settings.endpoint,
              Policy.allowed(slot.token,for:slot.settings.endpoint),
              slot.settings.authenticated == !slot.token.isEmpty else { throw failure }
        return slot
    }
    static func settings(_ scope:HistoryScope) throws -> Policy.Settings? { try read(scope)?.settings }
    static func save(_ scope:HistoryScope,expected:Policy.Settings?,endpoint:URL?,
                     method:Policy.Method,token:String,keep:Bool) throws -> Policy.Settings? {
        let old = try read(scope)
        guard old?.settings == expected else { throw staleSettings }
        let query = attributes(scope)
        guard let endpoint else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw failure }
            return nil
        }
        var secret = token.trimmingCharacters(in:.whitespacesAndNewlines)
        if keep,secret.isEmpty {
            guard let old,old.settings.endpoint.absoluteString == endpoint.absoluteString else { throw staleSettings }
            secret = old.token
        }
        guard Policy.endpoint(endpoint.absoluteString) == endpoint,Policy.allowed(secret,for:endpoint),
              old.map({ $0.token.isEmpty || Policy.allowed($0.token,for:endpoint) }) ?? true else {
            throw Failure("请检查地址和令牌。令牌不得写在同步地址中。")
        }
        let next = Policy.Settings(revision:UUID(),endpoint:endpoint,method:method,authenticated:!secret.isEmpty)
        let data = try JSONEncoder().encode(Slot(settings:next,token:secret))
        let update:[String:Any] = [kSecValueData as String:data,
                                   kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = old == nil
            ? SecItemAdd(query.merging(update) { _,new in new } as CFDictionary,nil)
            : SecItemUpdate(query as CFDictionary,update as CFDictionary)
        guard status == errSecSuccess else { throw failure }
        return next
    }
    static func request(_ review:Policy.Review) throws -> Data {
        guard let slot = try read(review.scope),review.settings == slot.settings else { throw staleSettings }
        return try Policy.request(review,token:slot.token)
    }
}

// One pinned HTTP/1.1 connection. No cookie jar, automatic retry, redirect,
// credential challenge, disk cache or access to the response body from JS.
@MainActor private final class BookmarkHookClient {
    private static let resolver:OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private var ticket:CheckedContinuation<Int,Error>?
    private var lookup:Operation?
    private var connection:NWConnection?
    private var request:(@MainActor () throws -> Data)?
    private var header = Data()
    private var issued = false
    private var stopped = false
    private var timeout:Task<Void,Never>?
    private func end(_ result:Result<Int,Error>) {
        guard !stopped else { return }
        stopped = true
        timeout?.cancel()
        timeout = nil
        lookup?.cancel()
        lookup = nil
        request = nil
        connection?.pathUpdateHandler = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        ticket?.resume(with:result)
        ticket = nil
    }
    func cancel() { end(.failure(CancellationError())) }
    private func fail() {
        end(.failure(Failure(issued ? "未能确认同步结果，请先查看接收端，避免重复发送。" :
                                  "无法连接已配置的公网 HTTPS 接口，请检查网络、域名和证书。")))
    }
    private static func matches(_ path:NWPath?,_ address:Data,_ port:NWEndpoint.Port) -> Bool {
        guard case let .hostPort(host,actual)? = path?.remoteEndpoint,actual == port else { return false }
        switch host {
        case .ipv4(let value):return value.rawValue == address
        case .ipv6(let value):return value.rawValue == address
        default:return false
        }
    }
    private func receive() {
        guard !stopped,let connection else { return }
        connection.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] bytes,_,done,error in
            Task { @MainActor [weak self] in
                guard let self,!self.stopped else { return }
                if let bytes { self.header.append(bytes) }
                if let status = VideoBookmarkSyncPolicy.status(self.header) {
                    self.end(.success(status))
                } else if done || error != nil || self.header.count >= 32_772 {
                    self.fail()
                } else { self.receive() }
            }
        }
    }
    private func connect(_ address:Data?,host:String,port:NWEndpoint.Port) {
        guard !stopped else { return }
        guard let address,BpxImagePolicy.isPublic(address) else { fail(); return }
        let peer:NWEndpoint.Host
        if let ip = IPv4Address(address) { peer = .ipv4(ip) }
        else if let ip = IPv6Address(address) { peer = .ipv6(ip) }
        else { fail(); return }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(options,host)
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv12)
        sec_protocol_options_add_tls_application_protocol(options,"http/1.1")
        sec_protocol_options_set_verify_block(options,{ _,trust,complete in
            let chain = sec_trust_copy_ref(trust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true,host as CFString)
            guard SecTrustSetPolicies(chain,policy) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(chain,false) == errSecSuccess else { complete(false); return }
            complete(SecTrustEvaluateWithError(chain,nil))
        },DispatchQueue.global(qos:.utility))
        let parameters = NWParameters(tls:tls,tcp:NWProtocolTCP.Options())
        parameters.preferNoProxies = true
        let session = NWConnection(host:peer,port:port,using:parameters)
        connection = session
        session.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self,!self.stopped,let client = self.connection,case .ready = client.state else { return }
                if !Self.matches(path,address,port) { self.fail() }
            }
        }
        session.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self,!self.stopped,let client = self.connection else { return }
                switch state {
                case .ready:
                    guard !self.issued,case .ready = client.state,Self.matches(client.currentPath,address,port),
                          let local = BpxImageAddress.local(),!local.contains(address),let sign = self.request
                    else { self.fail(); return }
                    // Re-check the live session and Keychain on the main actor,
                    // immediately before enqueueing the only authorized send.
                    do {
                        let wire = try sign()
                        self.request = nil
                        self.issued = true
                        client.send(content:wire,completion:.contentProcessed { [weak self] error in
                            Task { @MainActor [weak self] in
                                guard let self,!self.stopped else { return }
                                if error != nil { self.fail() } else { self.receive() }
                            }
                        })
                    } catch { self.end(.failure(error)) }
                case .failed,.waiting,.cancelled:self.fail()
                default:break
                }
            }
        }
        session.start(queue:.main)
    }
    func run(url:URL,sign:@escaping @MainActor () throws -> Data) async throws -> Int {
        try Task.checkCancellation()
        guard !stopped,ticket == nil,let host = url.host,
              let raw = UInt16(exactly:url.port ?? 443),let port = NWEndpoint.Port(rawValue:raw)
        else { throw CancellationError() }
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (pending:CheckedContinuation<Int,Error>) in
                guard !self.stopped,!Task.isCancelled else { pending.resume(throwing:CancellationError()); return }
                self.ticket = pending
                self.request = sign
                self.timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for:.seconds(25)) } catch { return }
                    self?.fail()
                }
                let operation = BlockOperation { [weak self] in
                    let address = BpxImageAddress.resolve(host)
                    Task { @MainActor [weak self] in self?.connect(address,host:host,port:port) }
                }
                self.lookup = operation
                Self.resolver.addOperation(operation)
            }
        },onCancel:{ [weak self] in Task { @MainActor in self?.cancel() } })
    }
}

struct VideoBookmarkSync:View {
    private typealias Policy = VideoBookmarkSyncPolicy
    let scope:HistoryScope
    // Settings can be managed even after the final bookmark is deleted.
    // The standalone settings surface never has a payload or a send action.
    let payload:Data?
    let current:@MainActor () -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @State private var origin = UUID()
    @State private var ready = false
    @State private var saved:Policy.Settings?
    @State private var enabled = false
    @State private var address = ""
    @State private var method = Policy.Method.post
    @State private var token = ""
    @State private var keep = false
    @State private var review:Policy.Review?
    @State private var removal:Policy.Revocation?
    @State private var confirmingRemoval = false
    @State private var client:BookmarkHookClient?
    @State private var task:Task<Void,Never>?
    @State private var message:String?

    init(scope:HistoryScope,payload:Data?,current:@escaping @MainActor () -> Bool) {
        self.scope = scope
        self.payload = payload
        self.current = current
    }

    private var valid:Bool { current() && !privacy }
    private var unchanged:Bool {
        guard let saved,enabled else { return false }
        return saved.endpoint.absoluteString == address && method == saved.method &&
            token.isEmpty && keep == saved.authenticated
    }
    private func populate(_ value:Policy.Settings?) {
        saved = value
        enabled = value != nil
        address = value?.endpoint.absoluteString ?? ""
        method = value?.method ?? .post
        keep = value?.authenticated == true
        token = ""
        ready = true
    }
    private func load() {
        guard valid,phase == .active else { return }
        do { populate(try BookmarkHookVault.settings(scope)); message = nil }
        catch { message = "无法读取同步设置，请解锁后重试。" }
    }
    private func announceChange() {
        // No endpoint, token or bookmark content on the notification bus.
        NotificationCenter.default.post(name:BookmarkHookVault.changed,object:NSNumber(value:scope.primary),
                                        userInfo:["origin":origin])
    }
    private func askRemoval(_ settings:Policy.Settings) {
        guard valid,ready,phase == .active,settings == saved,removal == nil else { return }
        // Stop immediately. Dismissing the prompt must not resume a send.
        cancel()
        removal = Policy.Revocation(scope:scope,settings:settings)
        confirmingRemoval = true
    }
    private func remove(_ request:Policy.Revocation) {
        guard request == removal else { return }
        defer { removal = nil }
        guard valid,ready,phase == .active,client == nil,request.matches(scope:scope,settings:saved) else { return }
        do {
            // save compares the exact stored revision before deleting.
            _ = try BookmarkHookVault.save(scope,expected:request.settings,endpoint:nil,
                                          method:request.settings.method,token:"",keep:false)
            populate(nil)
            message = "已关闭当前账号的同步并清除本机设置。已发出的内容无法撤回。" +
                (request.settings.authenticated ? "请到接收端撤销令牌。" : "")
            announceChange()
        } catch {
            settingsChanged()
            message = "未能清除设置。请解锁设备并重新读取，已发出的内容可能已到达接收端。"
        }
    }
    private func save() {
        guard valid,enabled,ready,phase == .active,client == nil,review == nil,removal == nil else { return }
        guard let target = Policy.endpoint(address) else {
            message = "请填写公网 HTTPS 域名和接口路径，不要包含账号、密码或令牌。"
            return
        }
        do {
            let next = try BookmarkHookVault.save(scope,expected:saved,endpoint:target,
                                                  method:method,token:token,keep:keep)
            populate(next)
            message = "已保存。发送前还需确认内容。"
            announceChange()
        } catch { message = (error as? Failure)?.message ?? "设置未保存，请重新打开后再试。" }
    }
    private func prepare() {
        guard valid,phase == .active,unchanged,let payload,let saved,client == nil,review == nil,removal == nil else { return }
        do {
            let page = try Policy.review(scope:scope,settings:saved,payload:payload)
            // Reject an expired endpoint or secret echo before showing the preview.
            _ = try BookmarkHookVault.request(page)
            message = nil
            review = page
        } catch { message = (error as? Failure)?.message ?? "无法生成预览，请重新打开。" }
    }
    private func cancel() {
        let sending = client != nil
        task?.cancel()
        client?.cancel()
        task = nil
        client = nil
        review = nil
        confirmingRemoval = false
        removal = nil
        token = ""
        if sending { message = "已停止等待。发送中的内容可能已到达接收端，请先核对再试。" }
    }
    private func settingsChanged() {
        let sending = client != nil
        cancel()
        saved = nil
        ready = false
        address = ""
        enabled = false
        keep = false
        method = .post
        message = sending ? "同步设置已变化，已停止等待。已发出的内容可能已到达接收端，请先核对再试。" :
            "同步设置已变化，旧预览和未保存的令牌已清除。请重新读取设置。"
    }
    private func send(_ page:Policy.Review) {
        guard valid,phase == .active,unchanged,let payload,client == nil,page == review,removal == nil,
              page.matches(scope:scope,settings:saved,payload:payload) else { return }
        let job = BookmarkHookClient()
        client = job
        task = Task { @MainActor in
            defer {
                if client === job { client = nil; task = nil; review = nil }
            }
            do {
                try Task.checkCancellation()
                guard valid,client === job,review == page,phase == .active,
                      try BookmarkHookVault.settings(scope) == page.settings else { throw CancellationError() }
                let status = try await job.run(url:page.settings.endpoint) {
                    guard valid,phase == .active,client === job,review == page,unchanged,
                          page.matches(scope:scope,settings:saved,payload:payload) else { throw CancellationError() }
                    return try BookmarkHookVault.request(page)
                }
                try Task.checkCancellation()
                guard valid,client === job,review == page,try BookmarkHookVault.settings(scope) == page.settings
                else { throw CancellationError() }
                switch status {
                case 200..<300:message = "接收端已接受 \(page.count) 条书签（HTTP \(status)）。"
                case 300..<400:message = "接收端要求跳转（HTTP \(status)），已停止。请直接填写最终 HTTPS 地址。"
                default:message = "同步失败（HTTP \(status)），请检查地址和令牌。"
                }
            } catch {
                guard valid,client === job,!Task.isCancelled else { return }
                message = (error as? Failure)?.message ?? "本次确认已失效，请重新打开。"
            }
        }
    }
    @ViewBuilder private var settings:some View {
        Section {
            Toggle("启用自定义 Webhook 同步",isOn:$enabled)
            if enabled {
                TextField("https://notes.example.com/api/v1/memos",text:Binding(get:{ address },set:{ next in
                    if next != address { keep = false; token = ""; address = next }
                }))
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .privacySensitive().accessibilityLabel("公网 HTTPS 接口")
                Picker("请求方法",selection:$method) {
                    ForEach(Policy.Method.allCases,id:\.rawValue) { item in
                        Text(verbatim:item.rawValue).tag(item)
                    }
                }.pickerStyle(.segmented)
                if saved?.authenticated == true,address == saved?.endpoint.absoluteString,token.isEmpty {
                    Toggle("保留此地址的已存令牌",isOn:$keep)
                }
                SecureField("可选 Bearer 令牌",text:$token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            }
            if enabled {
                Button("保存同步设置") { save() }
                    .disabled(!ready || unchanged || phase != .active)
            }
        } header: { Text("自建笔记服务") } footer: {
            Text("默认关闭。地址和令牌只保存在这台设备上，按当前账号区分。更换地址后请重新输入令牌。关闭后点按清除按钮才能删除本机设置，远端令牌需要在接收端撤销。保存不会发送书签。")
        }
        if payload != nil,unchanged {
            Section {
                Button("预览本次同步内容") { prepare() }.disabled(phase != .active)
                    .accessibilityIdentifier("bookmark-webhook-preview")
            }
        }
    }
    @ViewBuilder private func confirmation(_ page:Policy.Review) -> some View {
        let target = page.settings.endpoint
        Section("请确认接收端") {
            LabeledContent("主机",value:target.host ?? "")
            LabeledContent("方法",value:page.settings.method.rawValue)
            LabeledContent("鉴权",value:page.settings.authenticated ? "使用此地址的 Bearer 令牌" : "无")
            Text(verbatim:target.absoluteString).font(.footnote).privacySensitive()
        }
        Section("当前视频 · \(page.count) 条书签") {
            Text(verbatim:page.markdown).font(.callout).privacySensitive()
            DisclosureGroup("完整 JSON · \(page.payload.count) 字节") {
                Text(verbatim:String(decoding:page.payload,as:UTF8.self))
                    .font(.caption.monospaced()).privacySensitive()
            }
        }
        Section {
            if client != nil {
                ProgressView("正在发送")
            } else {
                Button("确认发送至 \(target.host ?? "")") { send(page) }
                    .disabled(phase != .active || !valid).accessibilityIdentifier("bookmark-webhook-confirm")
            }
            Button(client == nil ? "返回修改" : "取消发送",role:.cancel) { cancel() }
        } footer: { Text("包含视频标题、UP 主、BV 号、链接和书签明细。每次仅发送一次，接收端收到的内容无法撤回。") }
    }
    var body:some View {
        NavigationStack {
            Form {
                if valid {
                    if let message { Text(verbatim:message).font(.footnote) }
                    if let review { confirmation(review) }
                    else if ready { settings }
                    else { Button("重新读取同步设置") { load() } }
                    if ready,let saved {
                        Section {
                            Button(client == nil ? "关闭并清除本机同步设置" : "停止发送并清除本机同步设置",role:.destructive) {
                                askRemoval(saved)
                            }
                            .disabled(phase != .active)
                            .accessibilityIdentifier("bookmark-webhook-revoke")
                            .confirmationDialog("关闭当前账号到 \(saved.endpoint.host ?? "") 的同步？",
                                isPresented:$confirmingRemoval,titleVisibility:.visible,presenting:removal) { request in
                                Button("清除本机地址和令牌",role:.destructive) { remove(request) }
                                Button("取消",role:.cancel) { if request == removal { removal = nil } }
                            } message: { request in
                                Text("本地书签会保留。已发出的内容无法撤回。" +
                                     (request.settings.authenticated ? "请另到接收端撤销令牌。" : ""))
                            }
                        }
                    }
                }
            }
            .navigationTitle(payload == nil ? "书签同步设置" : review == nil ? "视频书签同步" : "确认同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { cancel(); dismiss() }
                }
            }
        }
        .onChange(of:valid,initial:true) { _,available in
            if !available { cancel(); dismiss() }
            else if !ready { load() }
        }
        .onChange(of:scope) { cancel(); dismiss() }
        .onChange(of:confirmingRemoval) { if !confirmingRemoval { removal = nil } }
        .onChange(of:payload) { cancel(); message = "书签内容已变化，请重新确认。" }
        .onReceive(NotificationCenter.default.publisher(for:BookmarkHookVault.changed)) { change in
            guard (change.object as? NSNumber)?.intValue == scope.primary,
                  change.userInfo?["origin"] as? UUID != origin else { return }
            settingsChanged()
        }
        .onChange(of:phase) {
            if phase != .active { cancel(); return }
            guard valid else { return }
            if !ready { load(); return }
            do {
                if try BookmarkHookVault.settings(scope) != saved { settingsChanged() }
            } catch { settingsChanged() }
        }
        .onDisappear { cancel() }
    }
}
