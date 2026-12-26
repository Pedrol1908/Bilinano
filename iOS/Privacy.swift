// GPL-3.0 · PrivacyAuthenticationPolicy and PrivacyAuthenticationPrompt
import SwiftUI
import LocalAuthentication

@MainActor @Observable final class PrivacySession {
    private(set) var unlocked = false
    private(set) var busy = false
    private(set) var enabled = UserDefaults.standard.bool(forKey:"privacyLock")
    private var generation = 0
    private var current:LAContext?
    var locked: Bool { enabled && !unlocked }

    func lock() {
        generation += 1
        current?.invalidate()
        current = nil; busy = false; unlocked = false
    }
    func authenticate(change:Bool? = nil) async throws {
        guard !busy else { return }
        let token = generation
        busy = true
        let context = LAContext()
        current = context
        defer {
            if token == generation { busy = false; current = nil }
            context.invalidate()
        }
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) else {
            throw Failure("请先在系统设置中启用锁屏密码或生物识别")
        }
        let reason = change == nil ? "解锁 BiliPai 隐私内容" : "更改 BiliPai 隐私验证设置"
        let passed = try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason)
        guard token == generation,passed,!Task.isCancelled else { throw CancellationError() }
        if let change {
            UserDefaults.standard.set(change,forKey:"privacyLock")
            enabled = change
            unlocked = false
        } else { unlocked = true }
    }
}

struct PrivacyGate<Content: View>: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    var required = true
    @ViewBuilder var content: () -> Content
    @State private var failure:String?
    var body: some View {
        let privacy = library.privacy
        if required && privacy.locked {
            ContentUnavailableView {
                Label("隐私内容已锁定",systemImage:"lock.fill")
            } description: {
                Text(failure ?? "使用面容、指纹或锁屏密码继续")
            } actions: {
                Button("验证身份") {
                    failure = nil
                    Task {
                        do { try await privacy.authenticate() }
                        catch is CancellationError {}
                        catch { failure = "未能完成验证，请重试" }
                    }
                }.buttonStyle(.borderedProminent).disabled(privacy.busy || phase != .active)
            }
        } else if required && privacy.enabled && phase != .active {
            Color.canvas.overlay { Image(systemName:"lock.fill").font(.title) }.ignoresSafeArea()
        } else { content() }
    }
}

struct PrivacyControls: View {
    @Environment(Library.self) private var library
    @State private var problemText:String?
    var body: some View {
        let session = library.privacy
        Group {
            Toggle("隐私内容验证",isOn:Binding(get:{ session.enabled },set:{ next in
                Task {
                    do { try await session.authenticate(change:next) }
                    catch is CancellationError {}
                    catch { problemText = "设置未更改。请检查系统锁屏和身份验证权限。" }
                }
            })).disabled(session.busy)
            if session.enabled && session.unlocked {
                Button("立即锁定") { session.lock() }
            }
            Text("保护搜索、历史、稍后再看、收藏、离线列表、消息及本机笔记等入口。应用进入后台或切换账号后需重新验证。不会加密原有媒体文件。")
                .font(.footnote).foregroundStyle(.secondary)
        }.problem($problemText)
    }
}

struct Detail: View {
    let item:Media
    var jump:Int? = nil
    var playlist:[Media] = []
    var watchLater = false
    var exactEntry = false
    @Environment(Library.self) private var library
    var body:some View {
        PrivacyGate(required:!playlist.isEmpty || library.stored.contains(where:{ $0.id == item.key })) {
            DetailPlayer(item:item,jump:jump,playlist:playlist,watchLater:watchLater,exactEntry:exactEntry)
        }
    }
}
