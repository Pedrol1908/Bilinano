// GPL-3.0 · BiliPai LoginScreen, LoginViewModel and CaptchaManager.
import SwiftUI
import WebKit
import CoreImage.CIFilterBuiltins

struct LoginPage: View {
    enum Mode: String, CaseIterable {
        case sms = "短信", password = "密码", qr = "扫码", cookie = "Cookie"
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    #if DEBUG && targetEnvironment(simulator)
    @State private var mode: Mode = ProcessInfo.processInfo.arguments.contains("--password") ? .password : .sms
    #else
    @State private var mode: Mode = .sms
    #endif
    @State private var busy = false
    @State private var error: String?
    @State private var work: Task<Void,Never>?
    @State private var challenge: Puzzle?
    @State private var regions = CallingRegion.defaults
    @State private var region = CallingRegion.defaults[0]
    @State private var phone = ""
    @State private var username = ""
    @State private var password = ""
    @State private var cookie = ""
    @State private var code = ""
    @State private var ticket = ""
    @State private var sentTo = ""
    @State private var appLogin = false
    @State private var nextSend = Date.distantPast
    @State private var tv = true
    @State private var retry = 0
    @State private var qr: UIImage?
    @State private var status = ""
    @State private var web = false
    @State private var continuation: LoginContinuation?
    private var address: String { "\(appLogin):\(region.id):\(region.code):\(phone)" }
    private var loginProfile:HDLogin {
        HDLogin(model:UIDevice.current.model,system:UIDevice.current.systemName + UIDevice.current.systemVersion)
    }
    private var validCode: Bool { Passport.validCode(code) && ticket != "" && sentTo == address }

    var body: some View {
        NavigationStack {
            Form {
                if let verification = continuation {
                    LoginSecurity(verification:verification, finish:finish, cancel:{
                        continuation = nil
                        error = nil
                    }, official:{ web = true })
                    .id(verification.id)
                } else {
                    Section {
                        Picker("登录方式", selection: $mode) {
                            ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).disabled(busy).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                    Group {
                        if mode == .sms || mode == .password {
                            Section {
                                Picker("登录接口",selection:$appLogin) {
                                    Text("网页").tag(false)
                                    Text("BiliPai HD").tag(true)
                                }
                            } footer: {
                                if appLogin {
                                    Text("使用上游 HD 登录接口，设备记录可能显示 Android HD。平台可能要求额外验证。")
                                }
                            }
                        }
                        switch mode {
                        case .sms: smsForm
                        case .password:
                            Section {
                                TextField("手机号或邮箱", text: $username).textContentType(.username)
                                SecureField("密码", text: $password).textContentType(.password)
                            } footer: { Text("密码经哔哩哔哩公钥加密，应用不会保存密码。") }
                            submit(!username.trimmed.isEmpty && !password.isEmpty) { verify() }
                        case .cookie:
                            Section {
                                SecureField("粘贴本人的 Cookie", text: $cookie).privacySensitive()
                            } footer: {
                                Text("需含 SESSDATA。缺少 bili_jct 时不能点赞和发送评论。Cookie 等同于登录凭据，请勿分享。")
                            }
                            submit(!cookie.trimmed.isEmpty) {
                                run { finish(try await Service.shared.accept(Passport.parse(cookie))) }
                            }
                        case .qr: qrForm
                        }
                    }.textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                    if busy { ProgressView().frame(maxWidth: .infinity) }
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                    Section {
                        NavigationLink { TransferScreen(sending:false) } label: { Label("从另一台 BiliPai 接收登录",systemImage:"iphone.gen3.radiowaves.left.and.right") }.disabled(busy)
                        Button("使用哔哩哔哩官方网页登录") { continuation = nil; web = true }.disabled(busy)
                    } footer: {
                        Text("仅登录自己的账号。登录成功后，会话保存在本机钥匙串中。额外身份验证可在官方网页完成。")
                    }
                }
            }
            .navigationTitle(library.account == nil ? "登录哔哩哔哩" : "添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { close() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .onChange(of:mode) { resetForm() }
            .onChange(of:appLogin) { resetForm() }
            .onChange(of:address) {
                if !sentTo.isEmpty && sentTo != address { sentTo = ""; ticket = ""; code = "" }
            }
            .sheet(item: $challenge) { puzzle in
                NavigationStack {
                    Verification(puzzle: puzzle) { fields in
                        guard challenge?.id == puzzle.id else { return }
                        challenge = nil
                        if let fields { verified(fields) } else { password = ""; error = "验证未完成，请重试" }
                    }
                    .navigationTitle("完成安全验证").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("取消") { challenge = nil; password = "" } }
                    .interactiveDismissDisabled()
                }
            }
            .sheet(isPresented: $web) {
                OfficialLogin(target:continuation?.url) { account in
                    web = false
                    finish(account)
                }
            }
        }
        .onDisappear { work?.cancel(); resetForm() }
        .task {
            guard let raw = try? await Service.shared.request(.getCountryList) else { return }
            let choices = CallingRegion.parse(raw)
            if let current = choices.first(where: { $0.id == region.id }) { regions = choices; region = current }
        }
    }
    private func resetForm() {
        error = nil; password = ""; cookie = ""; code = ""
        continuation = nil; ticket = ""; sentTo = ""; challenge = nil
    }
    private var smsForm: some View {
        Group {
            Section {
                Picker("国家或地区", selection: $region) {
                    ForEach(regions) { Text("\($0.name) +\($0.code)").tag($0) }
                }.pickerStyle(.navigationLink)
                TextField("手机号", text: $phone).textContentType(.telephoneNumber).keyboardType(.numberPad)
                HStack {
                    TextField("短信验证码", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, Int(ceil(nextSend.timeIntervalSince(ctx.date))))
                        Button(left > 0 ? "\(left) 秒" : "获取验证码") { verify() }
                            .buttonStyle(.borderless).disabled(left > 0 || !region.accepts(phone))
                    }.fixedSize()
                }
            } footer: {
                if sentTo == address { Text("验证码已发送。更换手机号码后请重新获取。") }
                else if !phone.isEmpty && !region.accepts(phone) { Text("请按所选地区输入数字，不含区号。") }
            }
            submit(validCode) {
                run {
                    guard validCode else { throw Failure("请重新获取验证码") }
                    defer { code = "" }
                    if appLogin {
                        finish(try await Service.shared.signInHD(loginProfile,region:region,phone:phone,code:code,ticket:ticket))
                    } else {
                        let form = Passport.sms(region:region,phone:phone,code:code,key:ticket)
                        finish(try await Service.shared.signIn(.loginBySms,form))
                    }
                }
            }
        }
    }
    private func submit(_ enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("登录").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.borderedProminent).disabled(!enabled)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        error = nil; busy = true; continuation = nil
        work = Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch let needed as HDChallenge {
                guard appLogin, !Task.isCancelled else { return }
                do {
                    let raw:Wire
                    if let data = needed.data { raw = data }
                    else {
                        let result = try await Service.shared.request(.safeCenterPreCapture)
                        raw = try LoginContinuation.captcha(result)
                    }
                    let fresh = try await Puzzle.prepare(raw)
                    try Task.checkCancellation()
                    challenge = fresh
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription; password = "" }
                }
            }
            catch let verification as LoginContinuation {
                guard !Task.isCancelled else { return }
                password = ""; ticket = ""; code = ""; sentTo = ""
                continuation = verification
                self.error = nil
            }
            catch { if !Task.isCancelled { self.error = error.localizedDescription; password = "" } }
        }
    }
    private func verify() {
        if mode == .sms {
            guard nextSend <= .now,region.accepts(phone) else { return }
            code = ""; ticket = ""; sentTo = ""
        }
        if appLogin { submitHD(nil); return }
        run {
            let raw = try await Service.shared.request(.getCaptcha, ["source":"main_web"])
            let puzzle = try await Puzzle.prepare(raw)
            try Task.checkCancellation()
            challenge = puzzle
        }
    }
    private func submitHD(_ proof:[String:String]?) {
        run {
            if mode == .password {
                let account = try await Service.shared.signInHD(loginProfile,password:password,username:username,proof:proof)
                password = ""
                finish(account)
            } else if mode == .sms {
                guard region.accepts(phone),nextSend <= .now else { return }
                let destination = address
                let result = try await Service.shared.sendHDCode(loginProfile,region:region,phone:phone,proof:proof)
                try Task.checkCancellation()
                guard destination == address else { throw Failure("手机号已变化，请重新获取") }
                ticket = result; sentTo = destination; code = ""
                nextSend = .now.addingTimeInterval(60)
            }
        }
    }
    private func verified(_ proof: [String:String]) {
        if appLogin { submitHD(proof); return }
        run {
            if mode == .password {
                defer { password = "" }
                finish(try await Service.shared.signIn(password: password, username: username, proof: proof))
            } else if mode == .sms {
                var form = proof
                form["tel"] = phone; form["cid"] = String(region.id); form["source"] = "main_web"
                let raw = try await Service.shared.request(.sendSmsCode, form)
                guard !raw["captcha_key"].text.isEmpty else { throw Failure("验证码发送未完成，请稍后再试") }
                ticket = raw["captcha_key"].text; sentTo = address; code = ""
                nextSend = .now.addingTimeInterval(60)
            }
        }
    }
    private func finish(_ account: Account) {
        library.select(account)
        library.showLogin = false
    }
    private var qrForm: some View {
        Section {
            Picker("扫码类型", selection: $tv) {
                Text("TV 扫码").tag(true)
                Text("网页扫码").tag(false)
            }
            VStack(spacing: 14) {
                if let qr {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 220)
                        .padding(12).background(.white, in: .rect(cornerRadius: 14)).privacySensitive()
                } else if status.isEmpty { ProgressView() }
                Text(status).multilineTextAlignment(.center).font(.subheadline)
                Button("刷新二维码") { retry += 1 }.buttonStyle(.bordered)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        } footer: { Text("使用另一台设备的哔哩哔哩 App 扫码并确认。") }
        .task(id: "\(tv)-\(retry)-\(web)") {
            qr = nil; status = ""
            guard !web else { return }
            do {
                let kind = tv
                let (key, link) = try await Service.shared.qr(tv: kind)
                let generator = CIFilter.qrCodeGenerator()
                generator.message = Data(link.utf8)
                guard let output = generator.outputImage?.transformed(by: .init(scaleX: 9, y: 9)),
                      let image = CIContext().createCGImage(output, from: output.extent) else { throw Failure("生成二维码失败") }
                qr = UIImage(cgImage: image)
                status = "等待扫码"
                for _ in 0..<90 {
                    try await Task.sleep(for: .seconds(2))
                    switch try await Service.shared.poll(key, tv: kind) {
                    case .waiting: status = "等待扫码"
                    case .confirm: status = "已扫码，请在哔哩哔哩 App 确认"
                    case .authorized(let user): finish(user); return
                    }
                }
                throw Failure("二维码已过期，请刷新")
            } catch { if !Task.isCancelled { qr = nil; status = error.localizedDescription } }
        }
    }
}

struct Verification: UIViewRepresentable {
    let puzzle: Puzzle
    var complete: ([String:String]?) -> Void
    func makeCoordinator() -> Handler { Handler(parent: self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "proof")
        let web = WKWebView(frame: .zero, configuration: config)
        web.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{font:16px system-ui;text-align:center;padding-top:30vh;color-scheme:light dark}</style>
        <p id="hint">正在加载安全验证…</p>
        <script src="https://static.geetest.com/static/js/fullpage.0.0.0.js"></script>
        <script>
        const send = value => window.webkit.messageHandlers.proof.postMessage(value || {});
        try {
          const config = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(puzzle.config)'), c=>c.charCodeAt(0))));
          const captcha = window.Geetest(config)
            .onReady(() => { document.getElementById('hint').hidden = true; captcha.verify(); })
            .onSuccess(() => send(captcha.getValidate())).onError(() => send()).onClose(() => send());
        } catch (_) { send(); }
        </script>
        """, baseURL: URL(string: Service.site))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    static func dismantleUIView(_ web: WKWebView, coordinator: Handler) {
        web.stopLoading(); web.configuration.userContentController.removeScriptMessageHandler(forName: "proof")
    }
    final class Handler: NSObject, WKScriptMessageHandler {
        let parent: Verification
        var used = false
        init(parent: Verification) { self.parent = parent }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, !used else { return }
            used = true
            let data = Wire(message.body)
            let validate = data["geetest_validate"].text, security = data["geetest_seccode"].text
            guard !validate.isEmpty, !security.isEmpty else { parent.complete(nil); return }
            parent.complete(["token":parent.puzzle.token,"challenge":data["geetest_challenge"].text.or(parent.puzzle.challenge),
                             "validate":validate,"seccode":security])
        }
    }
}

private struct OfficialLogin: View {
    let target:URL?
    let finish: (Account) -> Void
    @Environment(\.dismiss) private var close
    @State private var store = WKWebsiteDataStore.nonPersistent()
    @State private var message: String?
    @State private var working = false
    var body: some View {
        NavigationStack {
            VStack {
                OfficialSite(store: store,target:target)
                if let message { Text(message).foregroundStyle(.red).font(.caption) }
                Button("已在官网登录，验证并返回") {
                    working = true
                    Task {
                        defer { working = false }
                        let all = await store.httpCookieStore.allCookies()
                        var values: [String:String] = [:]
                        for cookie in all where ["bilibili.com",".bilibili.com","passport.bilibili.com","www.bilibili.com"].contains(cookie.domain) {
                            values[cookie.name] = cookie.value
                        }
                        do { finish(try await Service.shared.accept(values)) }
                        catch { message = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).disabled(working)
            }
            .navigationTitle("哔哩哔哩官方登录").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { close() }.disabled(working) }
        }.interactiveDismissDisabled(working)
    }
}

private struct OfficialSite: UIViewRepresentable {
    let store: WKWebsiteDataStore
    let target:URL?
    func makeCoordinator() -> Policy { Policy() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: target ?? URL(string: "https://passport.bilibili.com/login")!))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    final class Policy: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
            let url = navigationAction.request.url
            let host = url?.host ?? ""
            decisionHandler(url?.scheme == "https" && url?.user == nil && url?.password == nil && (url?.port ?? 443) == 443 && (host == "bilibili.com" || host.hasSuffix(".bilibili.com")) ? .allow : .cancel)
        }
    }
}

struct AccountPicker: View {
    @Environment(Library.self) private var library
    @State private var accounts: [Account] = []
    @State private var working = false
    @State private var failure: String?
    @State private var removing: Account?
    var body: some View {
        List {
            Section {
                ForEach(accounts, id: \.id) { account in
                    Button {
                        working = true
                        Task {
                            defer { working = false }
                            do { library.select(try await Service.shared.activate(account)) }
                            catch { failure = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            Cover(account.face, symbol: "person.fill").frame(width: 42, height: 42).clipShape(Circle())
                            Text(account.name)
                            Spacer()
                            if account.id == library.account?.id { Image(systemName: "checkmark") }
                        }
                    }.disabled(account.id == library.account?.id)
                        .swipeActions { Button("移除", role: .destructive) { removing = account } }
                }
                Button { library.showLogin = true } label: { Label("添加账号", systemImage: "plus") }
            } footer: { Text("左滑移除本机保存的账号。切换时会重新核验登录状态。") }
            if working { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.red) }
        }.disabled(working).navigationTitle("账号管理")
            .task(id: library.showLogin) {
                do { accounts = try await Service.shared.accounts() } catch { failure = error.localizedDescription }
            }
            .confirmationDialog("从本机移除这个账号？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { user in
                Button("移除 \(user.name)", role: .destructive) {
                    Task {
                        do {
                            try await Service.shared.remove(user.id)
                            if user.id == library.account?.id { library.select(nil) }
                            accounts.removeAll { $0.id == user.id }
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
    }
}
