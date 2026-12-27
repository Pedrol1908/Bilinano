// GPL-3.0 · ContentFilterHistory.kt and ContentFilterHistoryScreen.kt.
import SwiftUI
import UIKit

@MainActor @Observable final class CommentHitHistory {
    static let shared = CommentHitHistory()
    private init() {}
    typealias Ticket = CommentHitPolicy.Ticket
    private var recent = CommentHitPolicy.Recent()

    static func allowed(_ scope:HistoryScope,library:Library) -> Bool {
        library.ready && !library.privacy.locked && !library.showLogin &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
            !UserDefaults.standard.bool(forKey:"privateMode") && UIApplication.shared.applicationState == .active
    }
    func purge() {
        recent = .init()
    }
    func begin(_ scope:HistoryScope,library:Library) -> Ticket? {
        guard !Task.isCancelled,Self.allowed(scope,library:library) else { return nil }
        if let existing = recent.ticket(scope) { return existing }
        return recent.begin(scope)
    }
    func ticket(_ scope:HistoryScope,library:Library) -> Ticket? {
        guard Self.allowed(scope,library:library) else { return nil }
        return recent.ticket(scope)
    }
    func publish(_ hits:[CommentHitPolicy.Hit],for request:Ticket,library:Library) {
        guard !hits.isEmpty,!Task.isCancelled,request == ticket(request.scope,library:library) else { return }
        var next = recent
        next.record(hits,for:request)
        if next.rows != recent.rows { recent = next }
    }
    func rows(_ request:Ticket,library:Library) -> [CommentHitPolicy.Hit] {
        request == ticket(request.scope,library:library) ? recent.rows : []
    }
    func clear(_ request:Ticket,library:Library) {
        guard request == ticket(request.scope,library:library) else { return }
        recent.clear(request)
    }
    func remove(_ hit:CommentHitPolicy.Hit,for request:Ticket,library:Library) {
        guard rows(request,library:library).contains(hit) else { return }
        recent.remove(hit,for:request)
    }
}

struct CommentHitList:View {
    let scope:HistoryScope
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(LocalCommentRules.storage) private var stored = Data()
    @State private var failure:String?
    private let history = CommentHitHistory.shared
    private var available:Bool {
        phase == .active && !privateMode && CommentHitHistory.allowed(scope,library:library)
    }
    private func allow(_ hit:CommentHitPolicy.Hit,for request:CommentHitHistory.Ticket) {
        guard available,request.scope == scope,hit.reason == .ai,hit.mid > 0,
              hit.mid != scope.primary,history.rows(request,library:library).contains(hit) else { return }
        var rules = LocalCommentRules.read(stored)
        guard !rules.detection.allowed.contains(hit.mid) else { return }
        rules.detection.set(.allow,for:hit.mid)
        do { stored = try JSONEncoder().encode(rules) }
        catch { failure = "未能保存本机排除设置" }
    }
    private func row(_ hit:CommentHitPolicy.Hit,request:CommentHitHistory.Ticket,
                     allowed:Set<Int>) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(verbatim:hit.text.trimmed.isEmpty ? "无文字内容" : hit.text)
                .fixedSize(horizontal:false,vertical:true)
            if !hit.author.trimmed.isEmpty {
                Text(verbatim:hit.author).font(.footnote).foregroundStyle(.secondary)
            }
            Text(hit.reason.title).font(.caption.weight(.medium)).foregroundStyle(.tint)
            if hit.reason == .ai,hit.mid > 0,hit.mid != scope.primary {
                if allowed.contains(hit.mid) {
                    Text("已排除此作者的 AI 识别").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button("此作者不作 AI 识别") { allow(hit,for:request) }
                        .buttonStyle(.borderless).font(.footnote)
                }
            }
        }
        .privacySensitive()
        .swipeActions {
            Button("移除记录",role:.destructive) {
                if available { history.remove(hit,for:request,library:library) }
            }
        }
    }
    var body:some View {
        let request = available ? history.ticket(scope,library:library) : nil
        let rows = request.map { history.rows($0,library:library) } ?? []
        let allowed = LocalCommentRules.read(stored).detection.allowed
        List {
            Section {
                if available,let request,!rows.isEmpty {
                    ForEach(rows) { hit in row(hit,request:request,allowed:allowed) }
                } else {
                    Text(available ? "暂无命中记录" : "当前状态下不显示记录").foregroundStyle(.secondary)
                }
            } header: {
                Text("当前会话最近 \(CommentHitPolicy.limit) 条评论")
            } footer: {
                Text("原文只保留在本机内存中。清空记录不会修改屏蔽规则。排除 UID 只影响 AI 识别，重复长评仍按原规则处理。")
            }
        }
        .navigationTitle("评论命中记录")
        .toolbar {
            if let request,!rows.isEmpty {
                ToolbarItem(placement:.primaryAction) {
                    Button("清空",role:.destructive) {
                        if available { history.clear(request,library:library) }
                    }.accessibilityIdentifier("comment-hits-clear")
                }
            }
        }
        .onChange(of:library.historyScope) { if scope != library.historyScope { dismiss() } }
        .onChange(of:privateMode) { if privateMode { dismiss() } }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { dismiss() } }
        .problem($failure)
    }
}
