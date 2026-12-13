// GPL-3.0 · LoginViewModel, LoginRiskPolicy and LoginActivitySettingsScreen.
import SwiftUI

struct LoginSecurity: View {
    let verification: LoginContinuation
    let finish: (Account) -> Void
    let cancel: () -> Void
    let official: () -> Void
    @State private var phone = ""
    @State private var code = ""
    @State private var ticket = ""
    @State private var nextSend = Date.distantPast
    @State private var challenge: Puzzle?
    @State private var busy = false
    @State private var failure: String?
    @State private var work: Task<Void,Never>?
    @State private var attempt = 0

    var body: some View {
        Section {
            Label("需要验证本人身份",systemImage:"lock.shield").font(.headline)
            if !phone.isEmpty {
                LabeledContent("绑定手机",value:phone).privacySensitive()
                TimelineView(.periodic(from:.now,by:1)) { tick in
                    let wait = max(0,Int(ceil(nextSend.timeIntervalSince(tick.date))))
                    Button(wait > 0 ? "\(wait) 秒后可重发" : (ticket.isEmpty ? "验证并发送短信" : "重新发送短信")) {
                        perform {
                            let raw = try await Service.shared.request(.safeCenterPreCapture)
                            let puzzle = try await Puzzle.prepare(LoginContinuation.captcha(raw))
                            try Task.checkCancellation()
                            challenge = puzzle
                        }
                    }.disabled(wait > 0 || busy)
                }
                if !ticket.isEmpty {
                    TextField("6 位短信验证码",text:$code).keyboardType(.numberPad)
                        .textContentType(.oneTimeCode).privacySensitive().disabled(busy)
                    Button("验证并登录") {
                        perform {
                            let account = try await Service.shared.confirmVerification(verification,code:code,ticket:ticket)
                            finish(account)
                        }
                    }.disabled(!Passport.validCode(code) || busy)
                }
            }
            if busy { ProgressView().frame(maxWidth:.infinity) }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red)
                if phone.isEmpty { Button("重新读取绑定信息") { attempt += 1 }.disabled(busy) }
            }
            Button("在官方安全中心继续",action:official).disabled(busy)
            Button("返回其他登录方式",action:cancel).disabled(busy)
        } footer: {
            Text("请确认登录由你本人发起。点击发送并通过验证后，哔哩哔哩会向绑定手机发送验证码。")
        }
        .task(id:attempt) {
            busy = true
            failure = nil
            defer { if !Task.isCancelled { busy = false } }
            do {
                let raw = try await Service.shared.request(.safeCenterGetInfo,["tmp_code":verification.temporary])
                try Task.checkCancellation()
                phone = try LoginContinuation.boundPhone(raw)
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .sheet(item:$challenge) { puzzle in
            NavigationStack {
                Verification(puzzle:puzzle) { proof in
                    guard challenge?.id == puzzle.id else { return }
                    challenge = nil
                    guard let proof else { failure = "验证未完成，请重试"; return }
                    perform {
                        let next = try await Service.shared.sendVerification(verification,proof:proof)
                        try Task.checkCancellation()
                        ticket = next
                        code = ""
                        nextSend = .now.addingTimeInterval(60)
                    }
                }
                .navigationTitle("完成安全验证").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { challenge = nil } }
            }
        }
        .onDisappear { work?.cancel(); code = ""; ticket = ""; challenge = nil }
    }

    private func perform(_ task: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        work = Task { @MainActor in
            defer { busy = false }
            do { try await task() }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

struct LoginActivityPage: View {
    @Environment(Library.self) private var library
    @State private var refresh = 0

    var body: some View {
        List {
            if let owner = library.account?.id {
                Text("当前账号 · UID \(owner)").font(.footnote).foregroundStyle(.secondary).privacySensitive()
                LoginActivitySection(owner:owner,devices:true,refresh:refresh).id("devices-\(owner)")
                LoginActivitySection(owner:owner,devices:false,refresh:refresh).id("log-\(owner)")
            } else { LoginPrompt() }
        }
        .navigationTitle("登录设备与记录")
        .toolbar {
            Button("刷新",systemImage:"arrow.clockwise") { refresh += 1 }.disabled(library.account == nil)
        }
    }
}

private struct LoginActivitySection: View {
    let owner:Int
    let devices:Bool
    let refresh:Int
    @State private var retry = 0
    @State private var loading = true
    @State private var problem:String?
    @State private var rows:[Wire]?

    var body: some View {
        Section(devices ? "登录设备" : "最近登录记录") {
            if loading { ProgressView() }
            if let problem {
                Text(problem + (rows == nil ? "" : " 已保留上次结果。")).font(.footnote).foregroundStyle(.secondary)
                Button("重试") { retry += 1 }.disabled(loading)
            }
            if let rows {
                if rows.isEmpty && !loading && problem == nil { Text(devices ? "暂无登录设备" : "暂无登录记录") }
                ForEach(Array(rows.enumerated()),id:\.offset) { _,item in
                    VStack(alignment:.leading,spacing:5) {
                        if devices {
                            HStack {
                                Text(item["device_name"].text.or("未知设备")).font(.headline)
                                if item["is_current_device"].yes {
                                    Text("当前设备").font(.caption.bold()).foregroundStyle(Color.accentColor)
                                }
                            }
                            Text("最近登录 · " + item["latest_login_at"].text.or("未知"))
                            Text("来源 · " + item["source"].text.or("未知"))
                        } else {
                            Text(item["time_at"].text.or("时间未知")).font(.headline)
                            Text("IP · " + item["ip"].text.or("未知")).monospacedDigit()
                            Text("地区 · " + item["geo"].text.or("未知"))
                        }
                    }.font(.subheadline).privacySensitive()
                }
            }
        }
        .task(id:"\(owner)-\(refresh)-\(retry)") {
            problem = nil
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await Service.shared.loginActivity(devices:devices,owner:owner)
                try Task.checkCancellation()
                rows = result
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
