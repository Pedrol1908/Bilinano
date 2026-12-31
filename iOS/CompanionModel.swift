import Foundation
import Security
import SwiftUI

@MainActor enum CompanionModel {
    static let changed = Notification.Name("BiliPai.CompanionModel.changed")
    private typealias Policy = CompanionModelPolicy
    private struct Slot:Codable {
        let endpoint:String
        let model:String
        let key:String
        var url:URL? {
            guard Policy.modelAllowed(model),Policy.keyAllowed(key),
                  let value = Policy.endpoint(endpoint + "#"),value.absoluteString == endpoint,
                  !(endpoint.removingPercentEncoding ?? endpoint).contains(key),!model.contains(key) else { return nil }
            return value
        }
    }
    private struct Store:Codable {
        // Optional for accounts whose original keychain entry predates generation controls.
        var generation:CompanionGeneration?
        var systemPrompt:String?
        var active:String?
        var slots:[String:Slot] = [:]
        var revision = UUID()
        // Updating only the reasoning preference invalidates pending calls,
        // but it must not erase completed turns for the same recipient.
        var conversation:UUID?
        var selected:Slot? { active.flatMap { slots[$0] } }
    }
    fileprivate struct Preview {
        let provider:String
        let active:String?
        let endpoint:String?
        let model:String?
        let generation:CompanionGeneration
        let systemPrompt:String
        let revision:UUID?
    }
    private static func attributes(_ scope:HistoryScope) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "BiliPai") + ".CompanionModel",
         kSecAttrAccount as String:"primary.\(scope.primary)",
         kSecAttrSynchronizable as String:false]
    }
    private static func read(_ scope:HistoryScope) throws -> Store {
        var attrs = attributes(scope)
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        var value:CFTypeRef?
        let status = SecItemCopyMatching(attrs as CFDictionary,&value)
        if status == errSecItemNotFound { return Store() }
        guard status == errSecSuccess,let data = value as? Data,
              let store = try? JSONDecoder().decode(Store.self,from:data) else {
            throw Failure("无法读取伴读模型，请解锁设备后重试")
        }
        return store
    }
    private static func write(_ store:Store,scope:HistoryScope) throws {
        let attrs = attributes(scope)
        let failure = Failure("未能更新钥匙串中的伴读设置")
        if store.slots.isEmpty {
            let status = SecItemDelete(attrs as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw failure }
            NotificationCenter.default.post(name:changed,object:scope.primary)
            return
        }
        var value = store
        value.revision = UUID()
        guard let data = try? JSONEncoder().encode(value) else { throw failure }
        let update:[String:Any] = [kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                   kSecValueData as String:data]
        var status = SecItemUpdate(attrs as CFDictionary,update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(attrs.merging(update) { _,new in new } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw failure }
        NotificationCenter.default.post(name:changed,object:scope.primary)
    }
    fileprivate static func preview(scope:HistoryScope,provider:String?) throws -> Preview {
        let store = try read(scope)
        let name = provider ?? store.active ?? "DeepSeek"
        let slot = store.slots[name]
        return Preview(provider:name,active:store.active,endpoint:slot?.endpoint,model:slot?.model,
                       generation:store.generation ?? .init(),systemPrompt:store.systemPrompt ?? "",revision:store.slots.isEmpty ? nil : store.revision)
    }
    private static func editable(_ preview:Preview,scope:HistoryScope) throws -> Store {
        let store = try read(scope)
        guard (store.slots.isEmpty ? nil : store.revision) == preview.revision,
              Policy.providers.contains(where:{ $0.id == preview.provider }) else {
            throw Failure("伴读设置已变更，请重新打开")
        }
        return store
    }
    fileprivate static func save(_ preview:Preview,scope:HistoryScope,address:String,model:String,key:String,
                                 generation:CompanionGeneration = .init(),systemPrompt:String = "") throws {
        var store = try editable(preview,scope:scope)
        let name = model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let url = Policy.endpoint(address) else { throw Failure("请填写有效的 HTTPS 地址，去掉参数和登录信息") }
        guard Policy.modelAllowed(name) else { throw Failure("请填写有效的模型名称") }
        var secret = key.trimmingCharacters(in:.whitespacesAndNewlines)
        if secret.isEmpty,let saved = store.slots[preview.provider],Policy.mayReuse(saved.endpoint,for:address) {
            secret = saved.key
        }
        guard Policy.keyAllowed(secret) else { throw Failure("请填写该服务地址对应的 API 密钥") }
        let slot = Slot(endpoint:url.absoluteString,model:name,key:secret)
        guard slot.url != nil else { throw Failure("请确认服务地址与模型名称中没有密钥") }
        guard let instructions = CompanionChatPolicy.instructions(systemPrompt),
              !instructions.contains(secret),!store.slots.values.contains(where:{ instructions.contains($0.key) })
        else { throw Failure("自定义提示词不能包含密钥、Cookie 或登录凭据") }
        store.systemPrompt = instructions.isEmpty ? nil : instructions
        store.slots[preview.provider] = slot
        store.active = preview.provider
        store.conversation = UUID()
        store.generation = generation
        try write(store,scope:scope)
    }
    fileprivate static func remove(_ preview:Preview,scope:HistoryScope) throws {
        var store = try editable(preview,scope:scope)
        store.slots[preview.provider] = nil
        store.conversation = UUID()
        if store.active == preview.provider { store.active = nil }
        try write(store,scope:scope)
    }
    static func configured(scope:HistoryScope) -> Bool { destination(scope:scope) != nil }
    static func supportsVision(scope:HistoryScope) -> Bool? {
        guard let store = try? read(scope),let slot = store.selected,slot.url != nil else { return nil }
        return Policy.supportsVision(slot.model)
    }
    static func destination(scope:HistoryScope) -> String? {
        guard let store = try? read(scope) else { return nil }
        return store.selected?.url?.host
    }
    struct Destination:Equatable {
        let host,model:String
        let systemPrompt:String
        let revision:UUID
        let conversation:UUID
        let effort:CompanionGeneration.Effort
    }
    static func active(scope:HistoryScope) -> Destination? {
        guard let store = try? read(scope),let slot = store.selected,let url = slot.url,let host = url.host else { return nil }
        let profile = CompanionGeneration.Profile(provider:store.active ?? "自定义",address:url,model:slot.model)
        return Destination(host:host,model:slot.model,systemPrompt:store.systemPrompt ?? "",revision:store.revision,
                           conversation:store.conversation ?? store.revision,
                           effort:profile.effective(store.generation?.effort ?? .auto))
    }
    static func cycleEffort(scope:HistoryScope,expected:UUID) throws {
        var store = try read(scope)
        guard store.revision == expected,let slot = store.selected,let url = slot.url else {
            throw Failure("伴读设置已变化，请重新选择思考强度。")
        }
        let profile = CompanionGeneration.Profile(provider:store.active ?? "自定义",address:url,model:slot.model)
        store.conversation = store.conversation ?? store.revision
        store.generation = profile.next(store.generation ?? .init())
        try write(store,scope:scope)
    }
    static func answer(scope:HistoryScope,messages:[CompanionModelMessage],expected:UUID,
                       answerBudget:Int? = nil,authorized:(@MainActor @Sendable () -> Bool)? = nil,
                       onText:(@MainActor @Sendable (String) -> Void)? = nil) async throws -> String {
        try Task.checkCancellation()
        guard authorized?() != false else { throw CancellationError() }
        let store = try read(scope)
        guard expected == store.revision else { throw Failure("服务商设置已变更，请重新确认后发送") }
        guard let slot = store.selected,let target = slot.url else { throw Failure("请先设置伴读模型") }
        guard !messages.contains(where:{ $0.content.contains(slot.key) }) else { throw Failure("内容可能含有密钥，已停止发送") }
        var request = URLRequest(url:target,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:90)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        let body = try Policy.body(model:slot.model,messages:messages,provider:store.active ?? "自定义",
                                   endpoint:target,generation:store.generation ?? .init())
        request.httpBody = try CompanionStreamPolicy.streamingBody(body)
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("text/event-stream, application/json",forHTTPHeaderField:"Accept")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        authorize(&request,key:slot.key)
        do {
            guard authorized?() != false else { throw CancellationError() }
            let value = try await send(request,key:slot.key,preview:onText != nil,answerBudget:answerBudget,
                                       validate:{
                try Task.checkCancellation()
                guard authorized?() != false else { throw CancellationError() }
                guard try read(scope).revision == expected else { throw Failure("模型设置已更改，本次回答已取消") }
            }) { text in
                try Task.checkCancellation()
                guard authorized?() != false else { throw CancellationError() }
                guard try read(scope).revision == expected else { throw Failure("模型设置已更改，本次回答已取消") }
                onText?(text)
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
            guard authorized?() != false else { throw CancellationError() }
            guard try read(scope).revision == store.revision else { throw Failure("模型设置已更改，本次回答已取消") }
            guard !value.contains(slot.key) else { throw Failure("回答可能含有密钥，已隐藏") }
            return value
        } catch let error as Failure { throw error }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let code = (error as? URLError)?.code {
                throw Failure(CompanionChatPolicy.networkMessage(code))
            }
            throw Failure("无法连接伴读服务，请检查网络和服务地址")
        }
    }
    private static func authorize(_ request:inout URLRequest,key:String) {
        request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization")
        if let target = request.url,target.host?.lowercased() == "api.anthropic.com",
           target.port == nil || target.port == 443 {
            request.setValue(key,forHTTPHeaderField:"x-api-key")
            request.setValue("2023-06-01",forHTTPHeaderField:"anthropic-version")
        }
    }
    // Listing is explicitly requested in settings. It never changes the key,
    // commits unsaved edits, or relies on a URL supplied by a remote model.
    fileprivate static func catalog(_ preview:Preview,scope:HistoryScope,address:String,
                                    key:String) async throws -> [CompanionListedModel] {
        try Task.checkCancellation()
        let store = try editable(preview,scope:scope)
        guard let chat = Policy.endpoint(address),let url = CompanionListedModel.catalogURL(for:chat)
        else { throw Failure("请先填写有效的 HTTPS 服务地址") }
        var secret = key.trimmingCharacters(in:.whitespacesAndNewlines)
        if secret.isEmpty,let slot = store.slots[preview.provider],slot.url?.absoluteString == chat.absoluteString {
            secret = slot.key
        }
        guard Policy.keyAllowed(secret) else { throw Failure("请填写该服务地址对应的 API 密钥") }
        guard !(chat.absoluteString.removingPercentEncoding ?? chat.absoluteString).contains(secret),
              !(url.absoluteString.removingPercentEncoding ?? url.absoluteString).contains(secret)
        else { throw Failure("请从服务地址中移除密钥") }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        authorize(&request,key:secret)
        do {
            let values = try await listedModels(request)
            try Task.checkCancellation()
            _ = try editable(preview,scope:scope)
            let safe = values.filter { !$0.id.contains(secret) }
            guard !safe.isEmpty else { throw Failure("没有可用的模型列表，请手动填写模型名称") }
            return safe
        } catch let error as Failure { throw error }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw Failure("获取模型列表失败，请检查网络或手动填写模型名称")
        }
    }
    private nonisolated static func listedModels(_ request:URLRequest) async throws -> [CompanionListedModel] {
        try await readResponse(request) { bytes,limit in
            var data = Data()
            for try await byte in bytes {
                if data.count % 1024 == 0 { try Task.checkCancellation() }
                guard data.count < limit else { throw Failure("模型响应过大，请缩短提问后再试") }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try CompanionListedModel.decode(data)
        }
    }
    private nonisolated static func send(_ request:URLRequest,key:String,preview:Bool,answerBudget:Int?,
                                         validate:@escaping @MainActor @Sendable () throws -> Void,
                                         publish:@MainActor @Sendable (String) throws -> Void) async throws -> String {
        // A JSON response is another encoding of this one call. Never replay a billable POST.
        try await readResponse(request,validate:validate) { bytes,limit in
            var stream = CompanionStreamPolicy()
            stream.answerBudget = answerBudget
            for try await byte in bytes {
                if stream.count % 1024 == 0 { try Task.checkCancellation() }
                guard stream.count < limit else { throw Failure("模型响应过大，请缩短提问后再试") }
                let changed = try stream.feed(byte)
                if stream.ended { break }
                if changed,preview,let text = try stream.preview(key:key,at:ProcessInfo.processInfo.systemUptime) {
                    try await publish(text)
                }
            }
            try Task.checkCancellation()
            let result = try stream.finish(key:key)
            if preview,result != stream.published { try await publish(result) }
            return result
        }
    }
    private nonisolated static func readResponse<T:Sendable>(_ request:URLRequest,
        validate:(@MainActor @Sendable () throws -> Void)? = nil,
        consume:@Sendable (URLSession.AsyncBytes,Int) async throws -> T) async throws -> T {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 180
        let client = URLSession(configuration:config)
        defer { client.invalidateAndCancel() }
        return try await withTaskCancellationHandler(operation:{
            // Actor hops and session creation are suspension boundaries. Check
            // the live visit and selection again before starting the one POST
            // and before accepting any response, including an HTTP failure.
            try await validate?()
            try Task.checkCancellation()
            let (bytes,raw) = try await client.bytes(for:request,delegate:NoExternalRedirect())
            try Task.checkCancellation()
            try await validate?()
            try Task.checkCancellation()
            let limit = try responseLimit(request,raw)
            return try await consume(bytes,limit)
        },onCancel:{ client.invalidateAndCancel() })
    }
    private nonisolated static func responseLimit(_ request:URLRequest,_ raw:URLResponse) throws -> Int {
        guard let http = raw as? HTTPURLResponse else { throw Failure("伴读服务响应异常") }
        switch http.statusCode {
        case 200..<300:break
        case 300..<400:throw Failure("服务地址要求跳转，请直接填写最终 HTTPS 地址")
        case 401,403:throw Failure("服务商拒绝访问，请检查 API 密钥与模型权限")
        case 402:throw Failure("请检查模型服务商的账户余额")
        case 404:throw Failure("没有找到对应的服务地址或模型")
        case 429:throw Failure("服务商限制了请求频率或额度，请稍后再试")
        case 500..<600:throw Failure("伴读服务暂不可用，请稍后再试")
        default:throw Failure("伴读请求被拒绝，请检查模型配置和输入内容")
        }
        let limit = request.httpMethod == "GET" ? CompanionListedModel.maxBytes :
            (http.mimeType == "application/json" ? Policy.maxEventBytes : Policy.maxStreamBytes)
        let oversized = Failure("模型响应过大，请缩短提问后再试")
        guard http.expectedContentLength <= Int64(limit) else { throw oversized }
        return limit
    }
}

struct CompanionModelSettings:View {
    let scope:HistoryScope
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var preview:CompanionModel.Preview?
    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var message = ""
    @State private var deleting = false
    @State private var generation = CompanionGeneration()
    @State private var systemPrompt = ""
    @State private var catalog:[CompanionListedModel] = []
    @State private var lookup:Task<Void,Never>?
    private var profile:CompanionGeneration.Profile {
        .init(provider:preview?.provider ?? "自定义",address:CompanionModelPolicy.endpoint(address),model:model)
    }
    private func stopLookup() {
        lookup?.cancel()
        lookup = nil
        catalog = []
    }
    private func requestCatalog() {
        guard current,let preview,lookup == nil else { return }
        message = ""
        catalog = []
        lookup = Task { @MainActor in
            defer { if !Task.isCancelled { lookup = nil } }
            guard !Task.isCancelled,current else { return }
            do {
                let entries = try await CompanionModel.catalog(preview,scope:scope,address:address,key:key)
                guard !Task.isCancelled,current else { return }
                catalog = entries
            } catch {
                if !Task.isCancelled,current { message = error.localizedDescription }
            }
        }
    }
    @ViewBuilder private var catalogActions:some View {
        if lookup != nil {
            Button("取消获取",action:stopLookup)
        } else {
            Button(catalog.isEmpty ? "获取服务商模型列表" : "刷新服务商模型列表",action:requestCatalog)
        }
        if !catalog.isEmpty {
            Menu("从列表选择（\(catalog.count)）") {
                ForEach(catalog) { entry in
                    Button { model = entry.id } label: { Text(verbatim:entry.label) }
                }
            }
        }
    }
    private var generationSection:some View {
        let rules = profile
        let currentEffort = rules.effective(generation.effort)
        return Section {
            Picker("思考强度",selection:Binding(get:{ currentEffort },set:{ generation.effort = $0 })) {
                ForEach(rules.efforts,id:\.self) { effort in Text(effort.label).tag(effort) }
            }
            if rules.permitsTemperature(currentEffort) {
                Picker("回答风格",selection:$generation.temperature) {
                    ForEach(CompanionGeneration.Temperature.allCases,id:\.self) { item in Text(item.label).tag(item) }
                }
            }
        } footer: {
            Text("思考强度可能影响响应时间和费用。模型不接受温度参数时将沿用模型默认风格。")
        }
    }
    private var current:Bool { !library.privacy.locked && scope.accepts(library.historyScope,loggedIn:library.account?.id) }
    private var provider:CompanionModelPolicy.Provider? {
        CompanionModelPolicy.providers.first { $0.id == preview?.provider }
    }
    private func load(_ name:String?) {
        stopLookup()
        key = ""
        address = ""
        model = ""
        message = ""
        preview = nil
        guard current else { return }
        do {
            let saved = try CompanionModel.preview(scope:scope,provider:name)
            preview = saved
            generation = saved.generation
            systemPrompt = saved.systemPrompt
            address = saved.endpoint.map(CompanionModelPolicy.editableAddress) ?? provider?.endpoint ?? ""
            model = saved.model ?? provider?.models.first ?? ""
        } catch { message = error.localizedDescription }
    }
    private func save() {
        guard current,let preview else { return }
        do {
            stopLookup()
            var preferences = generation
            preferences.effort = profile.effective(generation.effort)
            try CompanionModel.save(preview,scope:scope,address:address,model:model,key:key,generation:preferences,
                                    systemPrompt:systemPrompt)
            key = ""
            dismiss()
        } catch { message = error.localizedDescription }
    }
    private func remove() {
        guard current,let preview else { return }
        do {
            try CompanionModel.remove(preview,scope:scope)
            load(preview.provider)
        } catch { message = error.localizedDescription }
    }
    var body:some View {
        Form {
            if let preview,current {
                Section {
                    Picker("服务商",selection:Binding(get:{ preview.provider },set:{ load($0) })) {
                        ForEach(CompanionModelPolicy.providers) { entry in Text(entry.id).tag(entry.id) }
                    }
                    if let active = preview.active { LabeledContent("正在使用",value:active) }
                    TextField("HTTPS 服务地址",text:Binding(get:{ address },set:{ new in
                        if new != address { stopLookup(); key = "" }
                        address = new
                    }),axis:.vertical)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let host = CompanionModelPolicy.endpoint(address)?.host {
                        LabeledContent("请求发往",value:host)
                    }
                } footer: {
                    Text("支持兼容 Chat Completions 的服务。填写基础地址会自动补全路径，地址末尾加 # 可保留原路径。")
                }
                Section {
                    TextField("模型名称",text:$model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let provider,!provider.models.isEmpty {
                        Menu("选用预设模型") {
                            ForEach(provider.models,id:\.self) { name in Button(name) { model = name } }
                        }
                    }
                    SecureField(CompanionModelPolicy.mayReuse(preview.endpoint,for:address)
                                ? "已保存密钥，留空沿用" : "API 密钥",text:Binding(get:{ key },set:{ new in
                                    if key != new { stopLookup() }
                                    key = new
                                }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    catalogActions
                } footer: {
                    Text("密钥保存在本机钥匙串，按账号和服务商分开。修改地址后需重新输入密钥。获取列表时会携带密钥向上方主机请求模型目录。")
                }
                generationSection
                Section {
                    TextField("例如，回答时先列出视频中的时间点",text:Binding(
                        get:{ systemPrompt },
                        set:{ systemPrompt = CompanionChatPolicy.limited($0,to:CompanionChatPolicy.questionLimit) }),
                        axis:.vertical)
                        .lineLimit(3...9).autocorrectionDisabled().privacySensitive()
                    HStack {
                        Button("清空") { systemPrompt = "" }.disabled(systemPrompt.isEmpty)
                        Spacer()
                        Text("\(systemPrompt.utf16.count) / 2000").monospacedDigit().foregroundStyle(.secondary)
                    }
                } header: { Text("自定义系统提示词") } footer: {
                    Text("同一账号的伴读模型共用此设置。保存后，每次提问都会附上这段文字。")
                }
                Section {
                    Button("保存并启用",action:save)
                    if preview.endpoint != nil {
                        Button("删除此服务商配置",role:.destructive) { deleting = true }
                    }
                } footer: {
                    Text("保存不会发起请求。提问时所选文本和对话内容会发给该服务商，可能产生费用。")
                }
            }
            if !message.isEmpty {
                Section {
                    Text(message).foregroundStyle(.red)
                    if preview == nil { Button("重新读取") { load(nil) } }
                }
            }
        }
        .navigationTitle("伴读模型")
        .onAppear { if preview == nil { load(nil) } }
        .onDisappear { stopLookup(); key = "" }
        .onChange(of:current,initial:true) { _,valid in
            if !valid { stopLookup(); key = ""; systemPrompt = ""; preview = nil; dismiss() }
        }
        .confirmationDialog("删除此服务商保存在本机的地址、模型和密钥？",isPresented:$deleting,titleVisibility:.visible) {
            Button("删除配置",role:.destructive,action:remove)
        }
    }
}
