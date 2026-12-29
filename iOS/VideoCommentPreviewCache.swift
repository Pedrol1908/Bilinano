// GPL-3.0 · VideoCommentLoadPolicy and VideoCommentViewModel.
// Store only display text and the metadata used for local filtering.
// A snapshot cannot supply cursors, links, controls or mutable reply objects.
import SwiftUI
import UIKit

@MainActor @Observable final class VideoCommentPreviewCache {
    static let shared = VideoCommentPreviewCache()
    private init() {}

    fileprivate struct Key:Hashable {
        let subject:Subject
        let scope:HistoryScope
        let sort:Int
    }
    struct Request:Equatable {
        fileprivate let key:Key
        let id = UUID()
    }
    fileprivate struct Entry {
        let id = UUID()
        let deadline:ContinuousClock.Instant
        let rows:[CommentContent]
        let evidence:[CommentContent]
    }
    @ObservationIgnored private weak var library:Library?
    private var entries = [Key:Entry]()
    private var pending = [Key:UUID]()
    @ObservationIgnored private var order = [Key]()
    @ObservationIgnored private var timers = [Key:Task<Void,Never>]()
    @ObservationIgnored private var writes = [UUID:Subject]()

    // The detail and portrait hosts can coexist while borrowing the same
    // player. Share confirmed deletions with live roots only. No reply text,
    // cursors, IDs or decisions survive here when a page goes away.
    private final class LivePage {
        weak var page:VideoCommentPage?
        init(_ page:VideoCommentPage) { self.page = page }
    }
    @ObservationIgnored private var live = [LivePage]()
    func register(_ page:VideoCommentPage) {
        guard page.threadID == nil else { return }
        live.removeAll { $0.page == nil || $0.page === page }
        live.append(LivePage(page))
    }
    func deleting(_ id:String,elsewhere origin:VideoCommentPage) -> Bool {
        live.contains {
            guard let page = $0.page,page !== origin,page.session == origin.session,
                  page.subject == origin.subject else { return false }
            return page.pendingDeletion(id)
        }
    }
    // Read pending state from other live hosts only. Do not create a second
    // persistent action cache or retain a reply after its page disappears.
    func reacting(_ id:String,elsewhere origin:VideoCommentPage) -> Bool {
        live.contains {
            guard let page = $0.page,page !== origin,page.session == origin.session,
                  page.subject == origin.subject else { return false }
            return page.pendingReaction(id) != nil
        }
    }
    func reacted(_ ticket:VideoCommentPolicy.Reactions.Ticket,from origin:VideoCommentPage) {
        guard ticket.subject == origin.subject,ticket.scope == origin.session,
              !UserDefaults.standard.bool(forKey:"privateMode"),library?.historyScope == ticket.scope,
              library?.privacy.locked == false else { return }
        live.removeAll { $0.page == nil }
        for page in live.compactMap(\.page) where page !== origin &&
            page.session == ticket.scope && page.subject == ticket.subject {
            page.receiveReaction(ticket)
        }
    }
    func removed(_ ticket:VideoCommentPolicy.Removals.Ticket,under parent:Remark?,from origin:VideoCommentPage) {
        guard origin.session == ticket.scope,origin.subject == ticket.subject,origin.confirmed.deleted(ticket.id) else { return }
        live.removeAll { $0.page == nil }
        for page in live.compactMap(\.page) where page !== origin &&
            page.session == ticket.scope && page.subject == ticket.subject {
            page.receiveDeletion(ticket,under:parent)
        }
    }

    func connect(_ owner:Library) {
        if library !== owner { clear(); library = owner }
    }
    func clear() {
        live.removeAll { $0.page == nil }
        for owner in live { owner.page?.clearSamples() }
        pending.removeAll()
        entries.removeAll()
        order.removeAll()
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        // Outstanding writes must still suppress a new snapshot if the app
        // unlocks or changes viewer before the server response arrives.
    }
    private func remove(_ key:Key) {
        entries.removeValue(forKey:key)
        timers.removeValue(forKey:key)?.cancel()
        order.removeAll { $0 == key }
    }
    func invalidate(_ subject:Subject) {
        guard subject.type == 1 else { return }
        for owner in live where owner.page?.subject == subject { owner.page?.clearSamples() }
        for key in order.filter({ $0.subject == subject }) { remove(key) }
        pending = pending.filter { $0.key.subject != subject }
    }
    // Invalidate all sorts before the first write and after the last one.
    // A cancelled or ambiguous reply may have reached the service.
    func beginWrite(_ subject:Subject) -> UUID? {
        guard subject.type == 1 else { return nil }
        let id = UUID()
        writes[id] = subject
        invalidate(subject)
        return id
    }
    func endWrite(_ id:UUID?) {
        guard let id,let subject = writes.removeValue(forKey:id) else { return }
        invalidate(subject)
    }
    private func allowed(_ key:Key) -> Bool {
        guard key.subject.type == 1,(Int(key.subject.id) ?? 0) > 0,
              VideoCommentPolicy.supports(key.sort,thread:false),
              let library,library.ready,!library.privacy.locked,!library.showLogin,
              key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !UserDefaults.standard.bool(forKey:"privateMode"),
              UIApplication.shared.applicationState == .active,
              !writes.values.contains(key.subject) else { return false }
        return true
    }
    func begin(_ subject:Subject,scope:HistoryScope,sort:Int,preview:Bool) -> Request? {
        let key = Key(subject:subject,scope:scope,sort:sort)
        guard !Task.isCancelled,allowed(key) else { return nil }
        let request = Request(key:key)
        pending[key] = request.id
        if let entry = entries[key] {
            if entry.deadline <= ContinuousClock.now { remove(key) }
            else if preview {
                order.removeAll { $0 == key }
                order.append(key)
            }
        }
        return request
    }
    fileprivate func snapshot(_ request:Request,owner:Library) -> Entry? {
        let key = request.key
        guard library === owner,pending[key] == request.id,allowed(key),
              let entry = entries[key],ContinuousClock.now < entry.deadline else { return nil }
        return entry
    }
    func finish(_ request:Request,replaced:Bool,first:VideoCommentBatch?) {
        let key = request.key
        guard pending[key] == request.id else { return }
        pending.removeValue(forKey:key)
        guard replaced,!Task.isCancelled else { return }
        remove(key)
        guard allowed(key),let first,first.header?.disabled != true,
              !first.items.isEmpty,first.items.count <= 80 else { return }
        var seen = Set<String>()
        var rows = [CommentContent]()
        var evidence = [CommentContent]()
        var remaining = 512 * 1024
        func include(_ value:CommentContent) -> Bool {
            remaining -= value.body.utf8.count + value.name.utf8.count + value.signature.utf8.count
            remaining -= value.replyID.utf8.count + value.objectID.utf8.count
            remaining -= value.rootID.utf8.count + value.parentID.utf8.count
            for emote in value.emotes { remaining -= 32 + emote.utf8.count }
            for (key,url) in value.emoteImages { remaining -= 64 + key.utf8.count + url.absoluteString.utf8.count }
            for mention in value.mentioned.keys { remaining -= 48 + mention.utf8.count }
            guard remaining >= 0 else { return false }
            evidence.append(value)
            return true
        }
        for row in first.items where seen.insert(row.id).inserted {
            guard include(row.content) else { return }
            if !row.content.invisible,!row.content.body.trimmed.isEmpty { rows.append(row.content) }
            for child in row.previews {
                guard include(child.content.enclosing(row.id)) else { return }
            }
        }
        guard !rows.isEmpty else { return }
        // Android bounds the in-process cache to 12 keys and 80 first-page
        // replies per key. Limit the iOS preview to one minute as well.
        let deadline = ContinuousClock.now.advanced(by:.seconds(60))
        let entry = Entry(deadline:deadline,rows:rows,evidence:evidence)
        entries[key] = entry
        order.append(key)
        while order.count > 12,let oldest = order.first { remove(oldest) }
        let stamp = entry.id
        timers[key] = Task { [weak self] in
            do { try await ContinuousClock().sleep(until:deadline) } catch { return }
            guard !Task.isCancelled,self?.entries[key]?.id == stamp else { return }
            self?.remove(key)
        }
    }
}

// Separate view so the preview can neither seed the real list nor participate
// in search, BPX, scroll anchors, reply expansion or pull-to-refresh actions.
struct VideoCommentPendingPreview:View {
    let request:VideoCommentPreviewCache.Request
    let creator:Int
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    private struct Input:Equatable {
        let request,entry:UUID
        let viewer,creator:Int
        let rules:Data
    }
    private struct PreviewRow:Identifiable {
        let id:String
        let name:String
        let text:String
    }
    private struct Preview {
        let input:Input
        let rows:[PreviewRow]
    }
    @State private var preview:Preview?
    private var snapshot:VideoCommentPreviewCache.Entry? {
        guard !privateMode,phase == .active else { return nil }
        return VideoCommentPreviewCache.shared.snapshot(request,owner:library)
    }
    private var input:Input? {
        guard let snapshot else { return nil }
        return Input(request:request.id,entry:snapshot.id,viewer:library.account?.id ?? 0,creator:creator,rules:rules)
    }
    private func update(_ target:Input?) async {
        guard !Task.isCancelled else { return }
        guard let target,target == input,let snapshot else { preview = nil; return }
        var filter = LocalCommentFilter(LocalCommentRules.read(target.rules))
        let options = filter.rules.detection
        if options.active {
            filter.projection = await CommentProjectionPolicy.Worker().project(snapshot.evidence,options:options,
                creator:target.creator,viewer:target.viewer,session:request.key.scope.session)
        }
        guard !Task.isCancelled,target == input else { return }
        var rows = [PreviewRow]()
        for row in snapshot.rows where !filter.blocks(row) {
            if let label = filter.projection?.decision(row).label {
                rows.append(PreviewRow(id:row.replyID,name:"",text:label + " · 已折叠"))
            } else {
                rows.append(PreviewRow(id:row.replyID,name:row.name,text:row.body))
            }
            if rows.count == 8 { break }
        }
        preview = Preview(input:target,rows:rows)
    }
    var body:some View {
        let target = input
        VStack(alignment:.leading,spacing:12) {
            if let target,let preview,preview.input == target,!preview.rows.isEmpty {
                Label("正在刷新，以下是最近一次加载的评论",systemImage:"clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(preview.rows) { row in
                    VStack(alignment:.leading,spacing:6) {
                        if !row.name.isEmpty {
                            Text(verbatim:row.name).font(.subheadline.bold()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim:row.text).videoReadingText().lineLimit(4)
                    }
                    Divider()
                }
            }
        }
        .textSelection(.disabled).allowsHitTesting(false)
        .accessibilityIdentifier("video-comment-first-page-preview")
        .task(id:target) { await update(target) }
    }
}
