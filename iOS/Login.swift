// GPL-3.0 · BiliPai LoginScreen, LoginViewModel and CaptchaManager.
import SwiftUI
import WebKit
import Photos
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
    @State private var sms = SMSLogin()
    #if DEBUG && targetEnvironment(simulator)
    @State private var smsHD = !ProcessInfo.processInfo.arguments.contains("--sms-web-error")
    #else
    @State private var smsHD = true
    #endif
    @State private var passwordHD = false
    private var appLogin:Bool { mode == .sms ? smsHD : passwordHD }
    @State private var tv = true
    @State private var retry = 0
    @Environment(\.scenePhase) private var phase
    @State private var qr: IssuedLoginQR?
    @State private var status = ""
    @State private var web = false
    @State private var receiving = false
    @State private var continuation: LoginContinuation?
    private var address:SMSLogin.Destination { .init(region:region,phone:phone,hd:appLogin) }
    private var loginProfile:HDLogin {
        HDLogin(model:UIDevice.current.model,system:UIDevice.current.systemName + UIDevice.current.systemVersion)
    }
    private var validCode:Bool { sms.credential(for:address,code:code) != nil }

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
                                Picker("登录接口",selection:mode == .sms ? $smsHD : $passwordHD) {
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
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red).accessibilityIdentifier("passport-error")
                    }
                    Section {
                        Button { receiving = true } label: { Label("从另一台 BiliPai 接收登录",systemImage:"iphone.gen3.radiowaves.left.and.right") }.disabled(busy)
                        Button("使用哔哩哔哩官方网页登录") { continuation = nil; web = true }.disabled(busy)
                    } footer: {
                        Text("仅登录自己的账号。登录成功后，会话保存在本机钥匙串中。额外身份验证可在官方网页完成。")
                    }
                }
            }
            .navigationDestination(isPresented:$receiving) { TransferScreen(sending:false) }
            .navigationTitle(library.account == nil ? "登录哔哩哔哩" : "添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { close() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .onChange(of:mode) { resetForm() }
            .onChange(of:appLogin) { resetForm() }
            .onChange(of:address) {
                if mode == .sms { sms.invalidate(); code = ""; error = nil; challenge = nil }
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
        qr = nil; status = ""
        error = nil; password = ""; cookie = ""; code = ""
        continuation = nil; sms.invalidate(); challenge = nil
    }
    private var smsForm: some View {
        Group {
            Section {
                Picker("国家或地区", selection: $region) {
                    ForEach(regions) { Text("\($0.name) +\($0.code)").tag($0) }
                }.pickerStyle(.navigationLink)
                TextField("手机号", text: $phone).textContentType(.telephoneNumber).keyboardType(.numberPad)
                    .privacySensitive().accessibilityIdentifier("sms-phone")
                HStack {
                    TextField("短信验证码",text:Binding(get:{ code },set:{ value in
                        code = value.filter { !$0.isWhitespace && $0 != "-" }
                    })).textContentType(.oneTimeCode).keyboardType(.numberPad)
                        .privacySensitive().accessibilityIdentifier("sms-code")
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, Int(ceil(sms.nextSend.timeIntervalSince(ctx.date))))
                        Button(left > 0 ? "\(left) 秒" : "获取验证码") { verify() }
                            .buttonStyle(.borderless).disabled(left > 0 || !address.valid).accessibilityIdentifier("sms-send")
                    }.fixedSize()
                }
            } footer: {
                if sms.sent(to:address) {
                    Text("平台已接受发码请求，请查看尾号 \(address.phone.suffix(4)) 的短信。切换号码、地区或登录接口后需要重新获取。")
                        .accessibilityIdentifier("sms-ticket-accepted")
                    if !code.isEmpty && !Passport.validCode(code) { Text("请输入 6 位数字，保留开头的 0。") }
                } else if !phone.isEmpty && !address.valid {
                    Text(region.code == "86" ? "请输入中国大陆 11 位手机号。" : "请检查手机号码和所选地区。")
                }
            }
            submit(validCode) {
                run {
                    let target = address
                    guard let ticket = sms.credential(for:target,code:code) else { throw Failure("请重新获取验证码") }
                    defer { code = "" }
                    if target.hd {
                        finish(try await Service.shared.signInHD(loginProfile,region:target.region,phone:target.phone,code:code,ticket:ticket))
                    } else {
                        let form = Passport.sms(region:target.region,phone:target.phone,code:code,key:ticket)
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
            .accessibilityIdentifier("passport-submit")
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
                password = ""; sms.invalidate(); code = ""
                continuation = verification
                self.error = nil
            }
            catch {
                guard !Task.isCancelled else { return }
                password = ""
                if mode == .sms,let issue = error as? Failure,issue.code == 86005 {
                    let stage = sms.sent(to:address) ? "提交验证码" : "请求短信"
                    let suggestion = appLogin ? "请核对所选地区和手机号。" : "请核对地区，或切换至 BiliPai HD 后重新获取验证码。"
                    self.error = "\(appLogin ? "HD" : "网页")\(stage)时平台未接受号码格式（86005）。\(suggestion)"
                } else { self.error = error.localizedDescription }
            }
        }
    }
    private func verify() {
        if mode == .sms {
            guard !busy,sms.begin(address) else { return }
            code = ""
        }
        if appLogin { submitHD(nil); return }
        #if DEBUG && targetEnvironment(simulator)
        // The isolated UI test starts at the proof callback. Service refuses all network requests.
        if mode == .sms,ProcessInfo.processInfo.arguments.contains("--sms-input-check"),
           ProcessInfo.processInfo.arguments.contains("--sms-web-error") {
            verified(["token":"fixture","challenge":"fixture","validate":"offline-proof","seccode":"fixture"])
            return
        }
        #endif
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
                guard let request = sms.pending,request.destination == address,address.hd else { throw Failure("请重新获取验证码") }
                let result = try await Service.shared.sendHDCode(loginProfile,region:request.destination.region,phone:request.destination.phone,proof:proof)
                try Task.checkCancellation()
                try sms.confirm(result,for:request,current:address)
                code = ""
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
                guard let request = sms.pending,request.destination == address else { throw Failure("请重新获取验证码") }
                let raw = try await Service.shared.request(.sendSmsCode,try request.destination.webFields(proof))
                try Task.checkCancellation()
                try sms.confirm(raw["captcha_key"].text,for:request,current:address)
                code = ""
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
                if let qr,qr.tv == tv,qr.generation == retry {
                    if phase == .active && qr.expires > Date.now {
                        Image(uiImage:qr.image).interpolation(.none).resizable().scaledToFit().frame(maxWidth:230)
                            .background(.white,in:.rect(cornerRadius:12)).privacySensitive()
                            .accessibilityLabel("哔哩哔哩登录二维码")
                    } else { Image(systemName:"lock.fill").frame(height:180).accessibilityLabel("二维码已隐藏") }
                    if qr.canSave { SaveLoginQR(code:qr).id(qr.id) }
                } else if status.isEmpty { ProgressView() }
                Text(status).multilineTextAlignment(.center).font(.subheadline)
                Button("刷新二维码") { qr = nil; retry += 1 }.buttonStyle(.bordered)
                Button("切换到短信登录") { mode = .sms }.buttonStyle(.borderless)
            }.frame(maxWidth:.infinity).padding(.vertical,10)
        } footer: {
            Text("用另一台设备的哔哩哔哩 App 扫码。只有一台手机时，可先保存本次登录码，在官方 App 的“扫一扫”里从相册选择，核对设备并确认后再返回。")
        }
        .task(id:"\(tv)-\(retry)-\(web)-\(receiving)") { await pollQR() }
    }

    private func pollQR() async {
        qr = nil; status = ""
        guard !web,!receiving,mode == .qr else { return }
        let kind = tv, generation = retry
        do {
            let (key,link) = try await Service.shared.qr(tv:kind)
            try Task.checkCancellation()
            guard kind == tv,generation == retry,!web,!receiving,mode == .qr else { return }
            let item = try IssuedLoginQR(link:link,key:key,tv:kind,generation:generation)
            qr = item
            status = "等待扫码"
            while item.expires > Date.now {
                try await Task.sleep(for:.seconds(2))
                guard item.id == qr?.id,kind == tv,generation == retry,!web,!receiving,mode == .qr else { return }
                guard phase == .active else { continue }
                guard item.expires > Date.now else { break }
                let result = try await Service.shared.poll(key,tv:kind)
                try Task.checkCancellation()
                switch result {
                case .waiting: status = "等待扫码"
                case .confirm: status = "已扫码，请在哔哩哔哩 App 确认"
                case .authorized(let user): qr = nil; finish(user); return
                }
            }
            throw Failure("二维码已过期，请刷新")
        } catch {
            if !Task.isCancelled,kind == tv,generation == retry { qr = nil; status = error.localizedDescription }
        }
    }
}

// LoginScreen.TvQrLoginContent only saves an explicitly selected login QR.
// Transfer codes, account data and access tokens never enter this flow.
private struct IssuedLoginQR:Identifiable {
    let id = UUID()
    let image:UIImage
    let tv:Bool
    let generation:Int
    let canSave:Bool
    let expires = Date.now.addingTimeInterval(180)
    init(link:String,key:String,tv:Bool,generation:Int) throws {
        self.tv = tv
        self.generation = generation
        let parsed = LoginCode(link)
        let canonical:String?
        if let parsed {
            guard parsed.matches(key,tv:tv) else { throw Failure("登录码与请求不一致，请刷新") }
            canonical = parsed.url.absoluteString
        } else { canonical = nil }
        canSave = canonical != nil
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data((canonical ?? link).utf8)
        guard let output = generator.outputImage else { throw Failure("生成二维码失败") }
        let border = output.extent.insetBy(dx:-4,dy:-4)
        let white = CIImage(color:CIColor(red:1,green:1,blue:1)).cropped(to:border)
        let framed = output.composited(over:white).transformed(by:.init(scaleX:10,y:10))
        guard let bitmap = CIContext().createCGImage(framed,from:framed.extent) else { throw Failure("生成二维码失败") }
        image = UIImage(cgImage:bitmap)
    }
}

private struct SaveLoginQR:View {
    let code:IssuedLoginQR
    @State private var confirm = false
    @State private var saved = false
    @State private var saving = false
    @State private var visible = false
    @State private var feedback:String?
    var body:some View {
        VStack(spacing:8) {
            if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
            if saved {
                Button("打开哔哩哔哩") {
                    Task {
                        guard let url = URL(string:Service.site),code.expires > Date.now else { return }
                        if !(await UIApplication.shared.open(url,options:[.universalLinksOnly:true])) {
                            feedback = "请手动打开哔哩哔哩，在“扫一扫”中选择刚保存的图片。"
                        }
                    }
                }.buttonStyle(.borderedProminent)
            } else {
                Button(saving ? "正在保存…" : "保存登录码到相册") { confirm = true }
                    .buttonStyle(.borderedProminent).disabled(saving)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .confirmationDialog("保存本次登录二维码？",isPresented:$confirm,titleVisibility:.visible) {
            Button("保存到相册") { Task { await save() } }
            Button("取消",role:.cancel) {}
        } message: {
            Text("相册可能同步到其他设备。请勿转发登录码，确认登录后可在相册中删除。")
        }
    }
    private func save() async {
        guard !saving,!saved,visible,code.canSave,code.expires > Date.now else { return }
        saving = true
        defer { saving = false }
        let access = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard access == .authorized || access == .limited else {
            feedback = "未允许添加照片。可以在系统设置中授权，或改用另一台设备扫码。"
            return
        }
        guard visible,code.expires > Date.now,let png = code.image.pngData() else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with:.photo,data:png,options:nil)
            }
            saved = true
            feedback = "已保存。请在官方 App 确认后回到此页。"
        } catch { feedback = "未能保存登录码，请检查相册权限或使用另一台设备扫码。" }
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
        <script>
          const failed = () => {
            const hint = document.getElementById('hint');
            hint.hidden = false;
            hint.textContent = '安全验证加载失败，请取消后重试或使用官方网页登录。';
          };
          const loadTimer = setTimeout(failed, 18000);
        </script>
        <script src="https://static.geetest.com/static/js/fullpage.0.0.0.js" onerror="failed()"></script>
        <script>
        const send = value => window.webkit.messageHandlers.proof.postMessage(value || {});
        try {
          const config = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(puzzle.config)'), c=>c.charCodeAt(0))));
          const captcha = window.Geetest(config)
            .onReady(() => { clearTimeout(loadTimer); document.getElementById('hint').hidden = true; captcha.verify(); })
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
                            else { library.historyUserRemoved(user.id) }
                            accounts.removeAll { $0.id == user.id }
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
    }
}
